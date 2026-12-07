import Foundation
@_implementationOnly import whisper

/// Nhận dạng chính xác cả câu bằng whisper.cpp với mô hình chuyên cho từng ngôn ngữ
/// (PhoWhisper cho tiếng Việt, kotoba-whisper cho tiếng Nhật).
public final class WhisperTranscriber: @unchecked Sendable {
    private let ctx: OpaquePointer
    private let lock = NSLock()
    private let language: String
    /// 5 = chính xác nhất, 2 = cân bằng, 1 = greedy (nhanh nhất).
    private let beamSize: Int32
    /// Rút gọn cửa sổ âm thanh theo độ dài câu (nhanh hơn nhiều với câu ngắn, có thể kém chính xác hơn).
    private let shortAudioContext: Bool
    private let threads: Int32 = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))

    /// Câu whisper hay "bịa" ra khi đoạn âm thanh chỉ có tiếng ồn.
    private static let hallucinations: [String] = [
        "ご視聴ありがとうございました", "ご視聴ありがとうございます", "チャンネル登録", "お疲れ様でした。",
        "Hãy subscribe", "Cảm ơn các bạn đã theo dõi", "Hẹn gặp lại các bạn", "đăng ký kênh",
        "Subtitles by", "Thanks for watching",
    ]

    /// Bỏ chuỗi rác whisper hay sinh ra: "I I I I", ",,,,,", "E E E", chữ lặp vô nghĩa.
    static func clean(_ raw: String) -> String {
        var t = raw
        let patterns = [
            "(?:\\b[A-Za-z]\\b[\\s,.]*){3,}",   // I I I I / E E E E
            "[,.、。…]{3,}",                       // ,,,,, / ......
            "(.{1,8}?)\\1{4,}",                    // cùng một cụm lặp ≥5 lần
        ]
        for p in patterns {
            t = t.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        return t.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public init(modelPath: String, language: String, beamSize: Int = 5, shortAudioContext: Bool = false) throws {
        var params = whisper_context_default_params()
        params.use_gpu = true
        guard let c = whisper_init_from_file_with_params(modelPath, params) else {
            throw NSError(domain: "WhisperASR", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Không mở được mô hình nhận dạng (\(language))"])
        }
        ctx = c
        self.language = language
        self.beamSize = Int32(max(1, min(8, beamSize)))
        self.shortAudioContext = shortAudioContext
    }

    deinit {
        whisper_free(ctx)
    }

    /// Trả về chữ của cả đoạn âm thanh (16 kHz mono). `prompt`: vài câu trước để giữ ngữ cảnh.
    public func transcribe(samples: [Float], prompt: String? = nil) -> String {
        guard samples.count >= 3_200 else { return "" } // < 0,2 giây
        lock.lock()
        defer { lock.unlock() }

        var p = whisper_full_default_params(beamSize > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        if beamSize > 1 { p.beam_search.beam_size = beamSize } else { p.greedy.best_of = 1 }
        p.n_threads = threads
        p.no_context = true
        p.no_timestamps = true
        p.single_segment = false
        p.print_progress = false
        p.print_realtime = false
        p.print_timestamps = false
        p.print_special = false
        p.translate = false
        p.detect_language = false
        p.suppress_blank = true
        p.suppress_nst = true
        p.temperature = 0
        p.no_speech_thold = 0.6

        let langC = strdup(language)
        let promptC = prompt.flatMap { $0.isEmpty ? nil : strdup($0) }
        defer {
            free(langC)
            if let promptC { free(promptC) }
        }
        p.language = UnsafePointer(langC)
        if let promptC { p.initial_prompt = UnsafePointer(promptC) }

        // Đệm 0,3 giây im lặng hai đầu giúp whisper không cắt mất chữ đầu/cuối.
        let pad = [Float](repeating: 0, count: 4_800)
        let audio = pad + samples + pad
        if shortAudioContext {
            // 1500 khung = 30 giây ⇒ 50 khung/giây; chừa thêm 128 khung cho an toàn.
            let need = Int32((Double(audio.count) / 16_000 * 50).rounded(.up)) + 128
            p.audio_ctx = min(1500, need)
        }
        let rc = audio.withUnsafeBufferPointer { buf in
            whisper_full(ctx, p, buf.baseAddress, Int32(buf.count))
        }
        guard rc == 0 else { return "" }

        var parts: [String] = []
        for i in 0..<whisper_full_n_segments(ctx) {
            if whisper_full_get_segment_no_speech_prob(ctx, i) > 0.8 { continue }
            guard let c = whisper_full_get_segment_text(ctx, i) else { continue }
            let t = String(cString: c).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { parts.append(t) }
        }
        let sep = (language == "ja" || language == "zh") ? "" : " "
        let text = Self.clean(parts.joined(separator: sep))
        if Self.hallucinations.contains(where: { text.contains($0) }) && samples.count < 16_000 * 3 {
            return ""
        }
        return text
    }
}
