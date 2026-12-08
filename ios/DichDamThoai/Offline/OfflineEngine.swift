import Foundation
import MoonshineVoice
import LangID

/// Bộ máy dịch offline (chỉ cặp Tiếng Việt ⇄ Tiếng Nhật):
///   micro (PCM 16 kHz) → Moonshine (VAD + chữ chạy khi đang nói)
///   → câu chốt: whisper base nhận biết Việt/Nhật
///   → nhận dạng lại CẢ CÂU bằng mô hình chuyên (PhoWhisper / kotoba-whisper) cho chính xác từng từ
///   → lõi Rust (lượt nói, furigana, lịch sử) → dịch (Apple / TranslateGemma / kết hợp:
///     Apple hiện bản tạm ngay, TranslateGemma thay bằng bản sát nghĩa).
@available(iOS 26.0, *)
final class OfflineEngine: @unchecked Sendable {
    static let supportedPair: Set<String> = ["vi", "ja"]

    /// Lõi Rust của cuộc hội thoại hiện tại — gắn lại khi sang cuộc mới (không phải nạp lại mô hình).
    private var boundTranslator: Translator?
    private let bindLock = NSLock()
    private var translator: Translator {
        bindLock.lock(); defer { bindLock.unlock() }
        return boundTranslator!   // luôn được gắn (bind) trước khi có âm thanh
    }
    private let langA: String
    private let langB: String
    /// Có Apple ⇒ dịch nhanh; có Gemma ⇒ dịch sát nghĩa; có cả hai ⇒ chế độ kết hợp.
    private let apple: AppleOfflineTranslator?
    private let gemma: GemmaTranslator?
    /// Từ khoá riêng của người dùng, chia theo ngôn ngữ (chữ Nhật → "ja", còn lại → "vi").
    private let terms: [String: [String]]
    private let lid: LanguageIdentifier
    private let accurate: [String: WhisperTranscriber]

    private var transcribers: [String: Transcriber] = [:]
    private var streams: [String: MoonshineVoice.Stream] = [:]
    private var active: String
    /// Moonshine (chữ chạy) — tuần tự, không chạy trên luồng ghi âm.
    private let asrQueue = DispatchQueue(label: "offline.asr")
    /// Nhận biết ngôn ngữ + nhận dạng chính xác (nặng) — tách riêng để chữ chạy không bị khựng.
    private let finalQueue = DispatchQueue(label: "offline.final")
    /// Dịch tuần tự để giữ đúng thứ tự câu.
    private let mtQueue = DispatchQueue(label: "offline.mt")
    /// Chế độ kết hợp: Apple dịch bản tạm, chạy riêng để không phải chờ TranslateGemma.
    private let quickQueue = DispatchQueue(label: "offline.quick")
    /// Âm thanh các câu gần đây (để "Đổi ngôn ngữ câu này") — chỉ dùng trên finalQueue.
    private var audioByTurn: [UInt64: [Float]] = [:]
    private var audioOrder: [UInt64] = []
    /// Câu gần nhất của mỗi ngôn ngữ, làm ngữ cảnh cho whisper — chỉ dùng trên finalQueue.
    private var lastText: [String: String] = [:]
    var onError: ((String) -> Void)?
    /// Đang dừng: TranslateGemma ngừng ngay, câu còn lại dùng Apple (nếu có).
    private var stoppingFlag = false
    private let stopLock = NSLock()
    private var isStopping: Bool {
        stopLock.lock(); defer { stopLock.unlock() }
        return stoppingFlag
    }
    private func setStopping(_ v: Bool) {
        stopLock.lock(); stoppingFlag = v; stopLock.unlock()
    }

    private init(langA: String, langB: String,
                 apple: AppleOfflineTranslator?, gemma: GemmaTranslator?, terms: [String: [String]],
                 lid: LanguageIdentifier, accurate: [String: WhisperTranscriber],
                 transcribers: [String: Transcriber]) {
        self.langA = langA
        self.langB = langB
        self.apple = apple
        self.gemma = gemma
        self.terms = terms
        self.lid = lid
        self.accurate = accurate
        self.transcribers = transcribers
        self.active = langA
    }

    static func unsupportedReason(langA: String, langB: String) -> String? {
        Set([langA, langB]) == supportedPair ? nil
            : "Chế độ offline chỉ hỗ trợ cặp Tiếng Việt ⇄ Tiếng Nhật. Hãy chọn Người A/B là Việt và Nhật."
    }

    /// Gắn bộ máy vào cuộc hội thoại (lõi Rust) mới; xoá ngữ cảnh câu trước của cuộc cũ.
    func bind(_ translator: Translator) {
        bindLock.lock()
        let changed = boundTranslator !== translator
        boundTranslator = translator
        bindLock.unlock()
        if changed { finalQueue.async { [weak self] in self?.lastText = [:] } }
    }

    /// Chữ có kana/kanji ⇒ từ khoá tiếng Nhật.
    static func isJapanese(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
            || (0xFF66...0xFF9D).contains($0.value) }
    }

    // Gói kết quả nạp để chuyển giữa các luồng nạp song song.
    private struct WhisperSet: @unchecked Sendable { let lid: LanguageIdentifier; let acc: [String: WhisperTranscriber] }
    private struct MoonSet: @unchecked Sendable { let trs: [String: Transcriber] }
    private struct GemmaBox: @unchecked Sendable { let gemma: GemmaTranslator? }

    /// Nạp mô hình (đã tải sẵn) và tạo bộ máy. Gắn cuộc hội thoại sau bằng `bind(_:)`.
    /// - translatorMode: "apple" | "gemma" | "hybrid"; quality: "accurate" | "balanced" | "fast".
    static func make(langA: String, langB: String,
                     translatorMode: String, quality: String, customTerms: [String]) async throws -> OfflineEngine {
        // 1) Kiểm tra nhanh mọi điều kiện trước, để báo lỗi ngay thay vì nạp xong mới báo.
        if let r = unsupportedReason(langA: langA, langB: langB) { throw OfflineError(r) }
        guard OfflineCatalog.whisperPresent else {
            throw OfflineError("Chưa tải mô hình nhận biết ngôn ngữ. Vào Cài đặt → Offline để tải.")
        }
        let langs = [langA, langB]
        var archs: [String: ModelArch] = [:]
        for l in langs {
            guard let arch = OfflineCatalog.moonshineArch(for: l), OfflineCatalog.isSttPresent(l) else {
                throw OfflineError("Chưa tải mô hình chữ chạy \(Lang.name(l)). Vào Cài đặt → Offline để tải.")
            }
            guard OfflineCatalog.accuratePresent(l) else {
                throw OfflineError("Chưa tải mô hình nhận dạng chính xác \(Lang.name(l)). Vào Cài đặt → Offline để tải.")
            }
            archs[l] = arch
        }
        let needGemma = translatorMode == "gemma" || translatorMode == "hybrid"
        let needApple = translatorMode == "apple" || translatorMode == "hybrid"
        if needGemma, !OfflineCatalog.gemmaPresent {
            throw OfflineError("Chưa tải TranslateGemma. Vào Cài đặt → Offline để tải, hoặc chọn Apple Translation.")
        }
        if needApple {
            for (s, t) in [(langA, langB), (langB, langA)] {
                let ok = await AppleOfflineTranslator.isInstalled(from: s, to: t)
                if !ok {
                    throw OfflineError("Chưa tải gói dịch của Apple cho \(Lang.name(s)) → \(Lang.name(t)). Vào Cài đặt → Offline để tải.")
                }
            }
        }

        let termsByLang: [String: [String]] = [
            "ja": customTerms.filter { isJapanese($0) },
            "vi": customTerms.filter { !isJapanese($0) },
        ]
        let beam = quality == "accurate" ? 5 : (quality == "fast" ? 1 : 2)
        let fast = quality == "fast"

        // 2) Nạp song song 3 nhóm độc lập. Trong mỗi nhóm nạp tuần tự (cùng một thư viện).
        let whisperTask = Task.detached(priority: .userInitiated) { () throws -> WhisperSet in
            let lid = try LanguageIdentifier(modelPath: OfflineCatalog.whisperPath.path)
            var acc: [String: WhisperTranscriber] = [:]
            for l in langs {
                acc[l] = try WhisperTranscriber(modelPath: OfflineCatalog.accuratePath(l).path, language: l,
                                                beamSize: beam, shortAudioContext: fast)
            }
            return WhisperSet(lid: lid, acc: acc)
        }
        let moonTask = Task.detached(priority: .userInitiated) { () async throws -> MoonSet in
            var trs: [String: Transcriber] = [:]
            for l in langs {
                // Tiếng Nhật nhiều token/giây hơn chữ Latin: nâng giới hạn để chữ chạy không bị cắt cụt.
                let opts: [TranscriberOption]? = l == "ja"
                    ? [TranscriberOption(name: "max_tokens_per_second", value: "13.0")] : nil
                let tr = try await Transcriber.load(language: l, modelArch: archs[l]!, options: opts)
                if let t = termsByLang[l], !t.isEmpty { try? tr.setKeyterms(t) }
                trs[l] = tr
            }
            return MoonSet(trs: trs)
        }
        let gemmaTask = Task.detached(priority: .userInitiated) { () throws -> GemmaBox in
            GemmaBox(gemma: needGemma ? try GemmaTranslator(modelPath: OfflineCatalog.gemmaPath.path) : nil)
        }
        let w: WhisperSet, m: MoonSet, g: GemmaBox
        do {
            w = try await whisperTask.value
            m = try await moonTask.value
            g = try await gemmaTask.value
        } catch {
            // Chờ các nhóm còn lại xong rồi mới báo lỗi, để bộ nhớ được giải phóng hết.
            _ = try? await whisperTask.value
            _ = try? await moonTask.value
            _ = try? await gemmaTask.value
            throw error
        }

        let engine = OfflineEngine(langA: langA, langB: langB,
                                   apple: needApple ? AppleOfflineTranslator() : nil, gemma: g.gemma,
                                   terms: termsByLang, lid: w.lid, accurate: w.acc, transcribers: m.trs)
        try engine.asrQueue.sync { try engine.setupStreams() }
        return engine
    }

    private func setupStreams() throws {
        for (lang, tr) in transcribers {
            let stream = try tr.createStream(updateInterval: 0.3)
            stream.addListener { [weak self] event in
                self?.handle(event, from: lang)
            }
            streams[lang] = stream
        }
        try streams[active]?.start()
    }

    // MARK: - Âm thanh vào

    /// PCM 16-bit little-endian, 16 kHz, mono (cùng định dạng MicCapture gửi ra).
    func push(_ data: Data) {
        let samples: [Float] = data.withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float($0) / 32768 }
        }
        asrQueue.async { [weak self] in
            guard let self, let s = self.streams[self.active] else { return }
            do { try s.addAudio(samples, sampleRate: 16_000) } catch { self.onError?(error.localizedDescription) }
        }
    }

    /// Dừng: chốt câu cuối, chờ nhận dạng và dịch xong.
    func finish() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            asrQueue.async {
                try? self.streams[self.active]?.stop()
                cont.resume()
            }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            finalQueue.async { cont.resume() }
        }
        // Câu cuối đã nhận dạng xong ⇒ không chờ TranslateGemma (chạy CPU, có thể vài chục giây).
        setStopping(true)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            mtQueue.async { cont.resume() }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            quickQueue.async { cont.resume() }
        }
        setStopping(false)
    }

    // MARK: - Sự kiện Moonshine (chạy trên asrQueue)

    private func handle(_ event: TranscriptEvent, from lang: String) {
        guard lang == active else { return }
        let line = event.line
        if event is LineCompleted {
            complete(text: line.text, audio: line.audioData ?? [], streamLang: lang)
        } else if event is LineTextChanged || event is LineUpdated || event is LineStarted {
            if !line.isComplete && !line.text.isEmpty {
                _ = translator.localPartial(lang: lang, text: line.text)
            }
        } else if let err = event as? TranscriptError {
            onError?(err.error.localizedDescription)
        }
    }

    private func complete(text: String, audio: [Float], streamLang: String) {
        let quick = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quick.isEmpty || audio.count >= 8_000 else {
            _ = translator.localCommit(lang: streamLang, text: "")
            return
        }
        // Chốt ngay (chữ tạm của Moonshine) để câu tiếp theo không đè lên câu này.
        let id = translator.localCommit(lang: streamLang, text: quick.isEmpty ? "…" : quick)
        guard id != 0 else { return }
        finalQueue.async { [weak self] in
            self?.refine(turnId: id, quick: quick, audio: audio, streamLang: streamLang)
        }
    }

    // MARK: - Nhận dạng chính xác (chạy trên finalQueue)

    private func refine(turnId: UInt64, quick: String, audio: [Float], streamLang: String) {
        var lang = streamLang
        if let guess = lid.detect(samples: audio, candidates: [langA, langB]), guess.confidence >= 0.6 {
            lang = guess.lang
        }
        var text = accurate[lang]?.transcribe(samples: audio, prompt: whisperPrompt(lang, withLast: true)) ?? ""
        if text.isEmpty && lang == streamLang { text = quick }   // whisper không ra chữ: dùng chữ tạm
        translator.localReplace(turnId: turnId, lang: lang, text: text)
        guard !text.isEmpty else { return }                     // chỉ có tiếng ồn ⇒ ẩn

        lastText[lang] = String(text.suffix(120))
        remember(audio, for: turnId)
        if lang != active {
            // Người kia đang nói ⇒ chữ chạy chuyển sang mô hình của ngôn ngữ đó.
            asrQueue.async { [weak self] in self?.switchActive(to: lang) }
        }
        enqueueTranslation(turnId: turnId, text: text, from: lang)
    }

    private func switchActive(to lang: String) {
        guard lang != active, streams[lang] != nil else { return }
        let old = active
        active = lang
        try? streams[old]?.stop()   // sự kiện của luồng cũ bị bỏ qua (không còn active)
        try? streams[lang]?.start()
    }

    /// Ngữ cảnh cho whisper: câu trước (cùng ngôn ngữ) + từ khoá riêng (đặt cuối để không bị cắt).
    private func whisperPrompt(_ lang: String, withLast: Bool) -> String? {
        var parts: [String] = []
        if withLast, let last = lastText[lang], !last.isEmpty { parts.append(last) }
        if let t = terms[lang], !t.isEmpty {
            parts.append(String(t.joined(separator: lang == "ja" ? "、" : ", ").prefix(200)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func remember(_ audio: [Float], for id: UInt64) {
        guard !audio.isEmpty else { return }
        audioByTurn[id] = audio
        audioOrder.append(id)
        if audioOrder.count > 30 { audioByTurn.removeValue(forKey: audioOrder.removeFirst()) }
    }

    /// Chạy một tác vụ async và chờ xong (giữ thứ tự trên hàng đợi nối tiếp).
    private static func runBlocking(_ body: @escaping () async -> Void) {
        let sem = DispatchSemaphore(value: 0)
        Task {
            await body()
            sem.signal()
        }
        sem.wait()
    }

    private func enqueueTranslation(turnId: UInt64, text: String, from: String) {
        let to = translator.targetOf(lang: from)
        guard !to.isEmpty else { return }
        let translator = self.translator
        let apple = self.apple
        let gemma = self.gemma
        let onError = self.onError

        // Kết hợp: Apple dịch bản tạm ngay (~0,2 giây), hiện mờ trong lúc chờ TranslateGemma.
        if let apple, gemma != nil {
            quickQueue.async {
                Self.runBlocking {
                    if let out = try? await apple.translate(text, from: from, to: to), !out.isEmpty {
                        translator.localTranslationPartial(turnId: turnId, text: out)
                    }
                }
            }
        }

        mtQueue.async {
            Self.runBlocking {
                do {
                    var out = ""
                    if let gemma {
                        // Chỉ Gemma: hiện chữ dịch dần trong lúc sinh. Kết hợp: giữ bản tạm của Apple.
                        let stream: ((String) -> Void)? = apple == nil ? { partial in
                            if !partial.isEmpty { translator.localTranslationPartial(turnId: turnId, text: partial) }
                        } : nil
                        let stop: () -> Bool = { [weak self] in self?.isStopping ?? true }
                        do {
                            if stop() { throw CancellationError() }
                            out = try await gemma.translate(text, from: from, to: to,
                                                            onPartial: stream, shouldStop: stop)
                            // Bị dừng giữa chừng ⇒ bản Gemma chưa đủ câu, dùng Apple nếu có.
                            if stop() {
                                if let apple { out = try await apple.translate(text, from: from, to: to) }
                                else if !out.isEmpty { out += " …" }   // chỉ Gemma: giữ phần đã dịch
                            }
                        } catch {
                            guard let apple else { throw error }
                            out = try await apple.translate(text, from: from, to: to) // Gemma lỗi/dừng ⇒ Apple
                        }
                    } else if let apple {
                        out = try await apple.translate(text, from: from, to: to)
                    }
                    translator.localTranslation(turnId: turnId, text: out.isEmpty ? "⚠︎ (không dịch được)" : out)
                } catch is CancellationError {
                    translator.localTranslation(turnId: turnId, text: "⏹ (đã dừng trước khi dịch)")
                } catch {
                    translator.localTranslation(turnId: turnId, text: "⚠︎ (không dịch được)")
                    onError?("Lỗi dịch offline: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Người dùng báo nhận nhầm ngôn ngữ: nhận dạng lại bằng mô hình ngôn ngữ kia và dịch lại.
    func swapLanguage(turnId: UInt64, currentLang: String) {
        finalQueue.async { [self] in
            let other = currentLang == langA ? langB : langA
            guard let audio = audioByTurn[turnId] else {
                onError?("Không còn âm thanh của câu này để nhận dạng lại.")
                return
            }
            let text = accurate[other]?.transcribe(samples: audio, prompt: whisperPrompt(other, withLast: false)) ?? ""
            guard !text.isEmpty else {
                onError?("Không nhận dạng được câu này bằng \(Lang.name(other)).")
                return
            }
            translator.localReplace(turnId: turnId, lang: other, text: text)
            enqueueTranslation(turnId: turnId, text: text, from: other)
        }
    }
}

struct OfflineError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
