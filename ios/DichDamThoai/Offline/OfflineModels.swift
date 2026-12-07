import Foundation
import MoonshineVoice

/// Danh mục mô hình cho chế độ offline + tải về / kiểm tra.
enum OfflineCatalog {
    /// Ngôn ngữ Moonshine có mô hình nhận dạng, kèm kiến trúc nên dùng.
    static func moonshineArch(for lang: String) -> ModelArch? {
        switch lang {
        case "ja", "en", "es", "de": return .smallStreaming
        case "vi", "zh", "ar", "tl": return .tinyStreaming
        case "ko": return .tiny
        case "uk": return .base
        default: return nil
        }
    }

    static func sttSpec(_ lang: String) -> ModelSpec? {
        guard let arch = moonshineArch(for: lang) else { return nil }
        return .stt(language: lang, modelArch: arch)
    }

    /// Mô hình whisper base chỉ dùng để nhận biết đang nói tiếng gì (~148 MB).
    static let whisperURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin")!
    /// Nhận dạng chính xác (whisper.cpp, nén q5_0) — file do workflow models.yml đăng lên Releases.
    static let accurateURLs: [String: URL] = [
        "vi": URL(string: "https://github.com/Nochoiem/dich-dam-thoai/releases/download/models-v1/ggml-phowhisper-medium-q5_0.bin")!,
        "ja": URL(string: "https://github.com/Nochoiem/dich-dam-thoai/releases/download/models-v1/ggml-kotoba-whisper-v2.0-q5_0.bin")!,
    ]
    static let accurateNames: [String: String] = ["vi": "PhoWhisper-medium (VinAI)", "ja": "kotoba-whisper v2.0"]

    static func accuratePath(_ lang: String) -> URL {
        modelsDir.appendingPathComponent(accurateURLs[lang]?.lastPathComponent ?? "asr-\(lang).bin")
    }

    static func accuratePresent(_ lang: String) -> Bool { fileSize(accuratePath(lang)) > 300_000_000 }

    /// TranslateGemma 4B lượng tử hoá Q4_K_M (~2,5 GB).
    static let gemmaURL = URL(string: "https://huggingface.co/anilb/translategemma-gguf/resolve/main/translategemma-4b-it.Q4_K_M.gguf")!

    static var modelsDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("OfflineModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var d = dir
        try? d.setResourceValues(values)
        return dir
    }

    static var whisperPath: URL { modelsDir.appendingPathComponent("ggml-base.bin") }
    static var gemmaPath: URL { modelsDir.appendingPathComponent("translategemma-4b-it.Q4_K_M.gguf") }

    static func isSttPresent(_ lang: String) -> Bool {
        guard let spec = sttSpec(lang), let dir = try? ModelCache.directory(for: spec) else { return false }
        return AssetDownloader().isModelPresent(root: dir, spec: spec)
    }

    static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    static var whisperPresent: Bool { fileSize(whisperPath) > 100_000_000 }
    static var gemmaPresent: Bool { fileSize(gemmaPath) > 1_000_000_000 }

    static let englishNames: [String: String] = [
        "vi": "Vietnamese", "ja": "Japanese", "en": "English", "zh": "Chinese", "ko": "Korean",
        "es": "Spanish", "de": "German", "ar": "Arabic", "uk": "Ukrainian", "tl": "Filipino",
        "th": "Thai", "id": "Indonesian", "ms": "Malay", "fr": "French", "pt": "Portuguese",
        "it": "Italian", "ru": "Russian", "hi": "Hindi",
    ]
}

/// Tải một file lớn, báo tiến độ (dùng cho whisper và TranslateGemma).
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL!
    private var onProgress: ((Double) -> Void)?
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    func download(_ url: URL, to destination: URL, onProgress: @escaping (Double) -> Void) async throws {
        self.destination = destination
        self.onProgress = onProgress
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw NSError(domain: "Download", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "Máy chủ trả lỗi \(http.statusCode)"])
            }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            continuation?.resume()
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}
