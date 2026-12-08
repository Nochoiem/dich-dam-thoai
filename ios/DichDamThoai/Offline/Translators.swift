import Foundation
import Translation
import llama

/// Giao diện chung cho bộ dịch offline.
protocol OfflineTranslator: AnyObject, Sendable {
    func translate(_ text: String, from: String, to: String) async throws -> String
}

// MARK: - Apple Translation (có sẵn trong iOS, nhanh)

@available(iOS 26.0, *)
final class AppleOfflineTranslator: OfflineTranslator, @unchecked Sendable {
    private var sessions: [String: TranslationSession] = [:]
    private let lock = NSLock()

    private func session(_ from: String, _ to: String) -> TranslationSession {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(from)>\(to)"
        if let s = sessions[key] { return s }
        let s = TranslationSession(installedSource: Locale.Language(identifier: from),
                                   target: Locale.Language(identifier: to))
        sessions[key] = s
        return s
    }

    func translate(_ text: String, from: String, to: String) async throws -> String {
        let response = try await session(from, to).translate(text)
        return response.targetText
    }

    /// Gói ngôn ngữ của Apple đã tải về máy chưa.
    static func isInstalled(from: String, to: String) async -> Bool {
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: from),
                                                          to: Locale.Language(identifier: to))
        return status == .installed
    }
}

// MARK: - TranslateGemma 4B qua llama.cpp (chính xác hơn, cần tải ~2,5 GB)

@discardableResult
private func batchAdd(_ batch: OpaquePointer, _ id: llama_token, _ pos: llama_pos, _ logits: Bool) -> Int32 {
    let idx = llama_batch_ext_add_token(batch, 0, id)
    if idx < 0 { return idx }
    var p = pos
    llama_batch_ext_set_pos(batch, idx, &p)
    llama_batch_ext_set_output_logits(batch, idx, logits)
    return idx
}

final class GemmaTranslator: OfflineTranslator, @unchecked Sendable {
    private let model: OpaquePointer
    private let ctx: OpaquePointer
    private let vocab: OpaquePointer
    private let sampler: UnsafeMutablePointer<llama_sampler>
    private let batch: OpaquePointer
    private let queue = DispatchQueue(label: "gemma")

    init(modelPath: String) throws {
        llama_backend_init()
        // Chạy CPU + đọc thẳng file (mmap): trọng số là trang nhớ "sạch" iOS tự giải phóng/đọc lại được,
        // không chiếm RAM GPU cố định ⇒ không làm cả máy hết RAM khi chạy cùng PhoWhisper + kotoba.
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0
        mp.load_mode = LLAMA_LOAD_MODE_MMAP
        mp.use_extra_bufts = false   // không sắp xếp lại trọng số (sẽ chép 2,5 GB ra RAM thường)
        // Chỉ dùng CPU — không mở GPU (Metal) để khỏi tranh bộ nhớ GPU với PhoWhisper/kotoba.
        var devices: [ggml_backend_dev_t?] = [ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU), nil]
        let loaded: OpaquePointer? = devices.withUnsafeMutableBufferPointer { buf in
            mp.devices = buf.baseAddress
            return llama_model_load_from_file(modelPath, mp)
        }
        guard let m = loaded else {
            throw NSError(domain: "Gemma", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Không mở được TranslateGemma (thiếu bộ nhớ hoặc file hỏng)"])
        }
        var cp = llama_context_default_params()
        cp.n_ctx = 768                // câu hội thoại + 256 token dịch là đủ; KV nhỏ hơn
        cp.n_batch = 512
        cp.offload_kqv = false
        cp.op_offload = false         // không đẩy phép tính sang GPU
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        var ctxOpt = llama_init_from_model(m, cp)
        if ctxOpt == nil {
            // Thử lại một lần với ngữ cảnh nhỏ hơn (lúc máy đang thiếu bộ nhớ).
            cp.n_ctx = 512
            cp.n_batch = 256
            ctxOpt = llama_init_from_model(m, cp)
        }
        guard let c = ctxOpt else {
            llama_model_free(m)
            throw NSError(domain: "Gemma", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Không tạo được ngữ cảnh TranslateGemma (máy đang thiếu RAM — tắt bớt app chạy nền rồi thử lại)"])
        }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
        batch = llama_batch_ext_init(c)
    }

    deinit {
        llama_sampler_free(sampler)
        llama_batch_ext_free(batch)
        llama_free(ctx)
        llama_model_free(model)
    }

    private func tokenize(_ text: String) -> [llama_token] {
        let utf8Count = text.utf8.count
        let cap = utf8Count + 16
        var tokens = [llama_token](repeating: 0, count: cap)
        let n = llama_tokenize(vocab, text, Int32(utf8Count), &tokens, Int32(cap), true, true)
        return n > 0 ? Array(tokens.prefix(Int(n))) : []
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buf, 64, 0, false)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buf, -n, 0, false)
        }
        return buf.prefix(Int(max(n, 0))).map { UInt8(bitPattern: $0) }
    }

    /// Prompt theo đúng mẫu của TranslateGemma.
    static func prompt(_ text: String, from: String, to: String) -> String {
        let sl = OfflineCatalog.englishNames[from] ?? from
        let tl = OfflineCatalog.englishNames[to] ?? to
        return "<start_of_turn>user\n"
            + "You are a professional \(sl) (\(from)) to \(tl) (\(to)) translator. "
            + "Your goal is to accurately convey the meaning and nuances of the original \(sl) text "
            + "while adhering to \(tl) grammar, vocabulary, and cultural sensitivities.\n"
            + "Produce only the \(tl) translation, without any additional explanations or commentary. "
            + "Please translate the following \(sl) text into \(tl):\n\n\n"
            + text
            + "<end_of_turn>\n<start_of_turn>model\n"
    }

    private func run(_ text: String, from: String, to: String, onPartial: ((String) -> Void)?,
                     shouldStop: (() -> Bool)?) throws -> String {
        let tokens = tokenize(Self.prompt(text, from: from, to: to))
        guard !tokens.isEmpty, tokens.count < 900 else {
            throw NSError(domain: "Gemma", code: 3, userInfo: [NSLocalizedDescriptionKey: "Câu quá dài để dịch offline"])
        }
        llama_memory_clear(llama_get_memory(ctx), true)
        llama_sampler_reset(sampler)
        llama_batch_ext_clear(batch)
        for (i, t) in tokens.enumerated() {
            batchAdd(batch, t, Int32(i), i == tokens.count - 1)
        }
        guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
            throw NSError(domain: "Gemma", code: 4, userInfo: [NSLocalizedDescriptionKey: "Lỗi khi chạy TranslateGemma"])
        }
        var out: [UInt8] = []
        var pos = Int32(tokens.count)
        for step in 0..<256 {
            if shouldStop?() == true { break }   // người dùng bấm Dừng ⇒ ngừng ngay
            let tok = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            out.append(contentsOf: piece(tok))
            if let onPartial, step % 3 == 2 {
                // Hiện dần chữ đang sinh; bỏ ký tự UTF-8 còn dở ở cuối.
                var partial = String(decoding: out, as: UTF8.self)
                while partial.last == "\u{FFFD}" { partial.removeLast() }
                if let r = partial.range(of: "<end_of_turn>") { partial = String(partial[..<r.lowerBound]) }
                onPartial(partial.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            llama_batch_ext_clear(batch)
            batchAdd(batch, tok, pos, true)
            pos += 1
            if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 { break }
        }
        var s = String(decoding: out, as: UTF8.self)
        if let r = s.range(of: "<end_of_turn>") { s = String(s[..<r.lowerBound]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func translate(_ text: String, from: String, to: String) async throws -> String {
        try await translate(text, from: from, to: to, onPartial: nil, shouldStop: nil)
    }

    /// Như `translate`, kèm `onPartial` được gọi khi chữ dịch đang sinh dần.
    func translate(_ text: String, from: String, to: String,
                   onPartial: ((String) -> Void)?,
                   shouldStop: (() -> Bool)? = nil) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do { cont.resume(returning: try self.run(text, from: from, to: to, onPartial: onPartial, shouldStop: shouldStop)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }
}
