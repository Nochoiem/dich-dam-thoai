import Foundation
// Chỉ dùng whisper bên trong framework này để ggml của whisper không đụng ggml của llama.cpp.
@_implementationOnly import whisper

/// Nhận biết câu vừa nói là ngôn ngữ nào (chỉ so giữa 2 ngôn ngữ trong cặp)
/// bằng phần nhận diện ngôn ngữ của whisper (mô hình base, chạy trên máy).
public final class LanguageIdentifier: @unchecked Sendable {
    private let ctx: OpaquePointer
    private let lock = NSLock()
    private let threads: Int32 = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))

    public init(modelPath: String) throws {
        let params = whisper_context_default_params()
        guard let c = whisper_init_from_file_with_params(modelPath, params) else {
            throw NSError(domain: "LID", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Không mở được mô hình nhận biết ngôn ngữ"])
        }
        ctx = c
    }

    deinit {
        whisper_free(ctx)
    }

    /// Trả về mã ngôn ngữ có xác suất cao nhất trong `candidates`, kèm độ tin cậy (0–1).
    public func detect(samples: [Float], candidates: [String]) -> (lang: String, confidence: Float)? {
        guard samples.count >= 4_000 else { return nil } // < 0,25 giây: không đủ để đoán
        lock.lock()
        defer { lock.unlock() }
        let n = Int32(min(samples.count, 16_000 * 15))
        let ok = samples.withUnsafeBufferPointer { buf in
            whisper_pcm_to_mel(ctx, buf.baseAddress, n, threads)
        }
        guard ok == 0 else { return nil }
        var probs = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
        guard whisper_lang_auto_detect(ctx, 0, threads, &probs) >= 0 else { return nil }
        var scored: [(String, Float)] = []
        for code in candidates {
            let id = whisper_lang_id(code)
            if id >= 0, Int(id) < probs.count { scored.append((code, probs[Int(id)])) }
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }) else { return nil }
        let total = scored.reduce(Float(0)) { $0 + $1.1 }
        return (best.0, total > 0 ? best.1 / total : 0)
    }
}
