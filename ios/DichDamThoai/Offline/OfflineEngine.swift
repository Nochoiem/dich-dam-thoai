import Foundation
import MoonshineVoice
import LangID

/// Bộ máy dịch offline:
///   micro (PCM 16 kHz) → Moonshine (nhận dạng có VAD, dùng mô hình của ngôn ngữ đang nói)
///   → câu chốt: whisper nhận biết Việt/Nhật → nếu khác ngôn ngữ đang dùng thì nhận dạng lại
///   bằng mô hình kia → đẩy vào lõi Rust (lượt nói, furigana, lịch sử) → dịch (Apple / Gemma).
@available(iOS 26.0, *)
final class OfflineEngine: @unchecked Sendable {
    private let translator: Translator
    private let langA: String
    private let langB: String
    private let mt: OfflineTranslator
    private let lid: LanguageIdentifier

    private var transcribers: [String: Transcriber] = [:]
    private var streams: [String: MoonshineVoice.Stream] = [:]
    private var active: String
    /// Mọi thao tác với Moonshine chạy tuần tự trên hàng đợi này (không chạy trên luồng ghi âm).
    private let asrQueue = DispatchQueue(label: "offline.asr")
    /// Dịch tuần tự để giữ đúng thứ tự câu.
    private let mtQueue = DispatchQueue(label: "offline.mt")
    /// Âm thanh của các câu gần đây (để "đổi ngôn ngữ câu này").
    private var audioByTurn: [UInt64: [Float]] = [:]
    private var audioOrder: [UInt64] = []
    var onError: ((String) -> Void)?

    private init(translator: Translator, langA: String, langB: String,
                 mt: OfflineTranslator, lid: LanguageIdentifier,
                 transcribers: [String: Transcriber]) {
        self.translator = translator
        self.langA = langA
        self.langB = langB
        self.mt = mt
        self.lid = lid
        self.transcribers = transcribers
        self.active = langA
    }

    /// Kiểm tra cặp ngôn ngữ có hỗ trợ offline không.
    static func unsupportedReason(langA: String, langB: String) -> String? {
        for l in [langA, langB] where OfflineCatalog.moonshineArch(for: l) == nil {
            return "Chế độ offline chưa hỗ trợ nhận dạng \(Lang.name(l)). Hỗ trợ: Việt, Nhật, Anh, Trung, Hàn, Tây Ban Nha, Đức, Ả Rập, Ukraina, Philippines."
        }
        return nil
    }

    /// Nạp mô hình (đã tải sẵn) và tạo bộ máy.
    static func make(translator: Translator, langA: String, langB: String, useGemma: Bool) async throws -> OfflineEngine {
        if let r = unsupportedReason(langA: langA, langB: langB) { throw OfflineError(r) }
        guard OfflineCatalog.whisperPresent else {
            throw OfflineError("Chưa tải mô hình nhận biết ngôn ngữ. Vào Cài đặt → Offline để tải.")
        }
        var trs: [String: Transcriber] = [:]
        for l in [langA, langB] {
            guard let arch = OfflineCatalog.moonshineArch(for: l), OfflineCatalog.isSttPresent(l) else {
                throw OfflineError("Chưa tải mô hình nhận dạng \(Lang.name(l)). Vào Cài đặt → Offline để tải.")
            }
            trs[l] = try await Transcriber.load(language: l, modelArch: arch)
        }
        let lid = try LanguageIdentifier(modelPath: OfflineCatalog.whisperPath.path)
        let mt: OfflineTranslator
        if useGemma {
            guard OfflineCatalog.gemmaPresent else {
                throw OfflineError("Chưa tải TranslateGemma. Vào Cài đặt → Offline để tải, hoặc chọn Apple Translation.")
            }
            mt = try GemmaTranslator(modelPath: OfflineCatalog.gemmaPath.path)
        } else {
            for (s, t) in [(langA, langB), (langB, langA)] {
                let ok = await AppleOfflineTranslator.isInstalled(from: s, to: t)
                if !ok {
                    throw OfflineError("Chưa tải gói dịch của Apple cho \(Lang.name(s)) → \(Lang.name(t)). Vào Cài đặt → Offline để tải.")
                }
            }
            mt = AppleOfflineTranslator()
        }
        let engine = OfflineEngine(translator: translator, langA: langA, langB: langB, mt: mt, lid: lid, transcribers: trs)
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

    /// Dừng: chốt câu cuối, chờ dịch xong.
    func finish() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            asrQueue.async {
                try? self.streams[self.active]?.stop()
                cont.resume()
            }
        }
        // Chờ các bản dịch đang xếp hàng.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            mtQueue.async { cont.resume() }
        }
    }

    // MARK: - Sự kiện nhận dạng (chạy trên asrQueue)

    private func handle(_ event: TranscriptEvent, from lang: String) {
        guard lang == active else { return } // bỏ qua sự kiện của luồng không dùng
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

    private func join(_ t: Transcript, lang: String) -> String {
        let sep = (lang == "ja" || lang == "zh") ? "" : " "
        return t.lines.map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: sep)
    }

    private func complete(text: String, audio: [Float], streamLang: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Chốt ngay theo ngôn ngữ luồng hiện tại để câu tiếp theo không đè lên câu này.
        let id = translator.localCommit(lang: streamLang, text: clean)
        guard id != 0 || !audio.isEmpty else { return }

        var lang = streamLang
        var finalText = clean
        if let guess = lid.detect(samples: audio, candidates: [langA, langB]),
           guess.lang != streamLang, guess.confidence >= 0.6,
           let other = transcribers[guess.lang],
           let t = try? other.transcribeWithoutStreaming(audioData: audio) {
            let redo = join(t, lang: guess.lang)
            if !redo.isEmpty {
                lang = guess.lang
                finalText = redo
                if id != 0 {
                    translator.localReplace(turnId: id, lang: lang, text: finalText)
                } else {
                    _ = translator.localCommit(lang: lang, text: finalText)
                }
            }
        }
        let turnId = id != 0 ? id : (translator.turns().last?.id ?? 0)
        guard turnId != 0, !finalText.isEmpty else { return }
        remember(audio, for: turnId)

        // Người kia đang nói ⇒ chuyển sang mô hình nhận dạng của ngôn ngữ đó.
        // Hoãn tới sau khi luồng hiện tại xử lý xong (đang ở trong callback của nó).
        if lang != active { asrQueue.async { [weak self] in self?.switchActive(to: lang) } }
        enqueueTranslation(turnId: turnId, text: finalText, from: lang)
    }

    private func switchActive(to lang: String) {
        guard lang != active, streams[lang] != nil else { return }
        let old = active
        active = lang
        try? streams[old]?.stop()   // sự kiện của luồng cũ bị bỏ qua (không còn active)
        try? streams[lang]?.start()
    }

    private func remember(_ audio: [Float], for id: UInt64) {
        guard !audio.isEmpty else { return }
        audioByTurn[id] = audio
        audioOrder.append(id)
        if audioOrder.count > 30 { audioByTurn.removeValue(forKey: audioOrder.removeFirst()) }
    }

    private func enqueueTranslation(turnId: UInt64, text: String, from: String) {
        let to = translator.targetOf(lang: from)
        guard !to.isEmpty else { return }
        mtQueue.async { [mt, translator, weak self] in
            let sem = DispatchSemaphore(value: 0)
            Task {
                do {
                    let out = try await mt.translate(text, from: from, to: to)
                    translator.localTranslation(turnId: turnId, text: out.isEmpty ? "⚠︎ (không dịch được)" : out)
                } catch {
                    translator.localTranslation(turnId: turnId, text: "⚠︎ (không dịch được)")
                    self?.onError?("Lỗi dịch offline: \(error.localizedDescription)")
                }
                sem.signal()
            }
            sem.wait()
        }
    }

    /// Người dùng báo nhận biết sai ngôn ngữ: nhận dạng lại bằng mô hình kia và dịch lại.
    func swapLanguage(turnId: UInt64, currentLang: String) {
        asrQueue.async { [self] in
            let other = currentLang == langA ? langB : langA
            guard let audio = audioByTurn[turnId], let tr = transcribers[other],
                  let t = try? tr.transcribeWithoutStreaming(audioData: audio) else {
                onError?("Không còn âm thanh của câu này để nhận dạng lại.")
                return
            }
            let text = join(t, lang: other)
            guard !text.isEmpty else { return }
            translator.localReplace(turnId: turnId, lang: other, text: text)
            enqueueTranslation(turnId: turnId, text: text, from: other)
        }
    }

    func canSwap(turnId: UInt64) -> Bool {
        asrQueue.sync { audioByTurn[turnId] != nil }
    }
}

struct OfflineError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
