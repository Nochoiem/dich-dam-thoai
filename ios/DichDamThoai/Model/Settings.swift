import Foundation
import Security
import SwiftUI

/// Lưu API key trong Keychain (mã hoá, không đồng bộ iCloud).
enum Keychain {
    private static let service = "DichDamThoai"

    static func get(_ account: String) -> String {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Cài đặt người dùng. Key nằm trong Keychain, phần còn lại trong UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    private static let ud = UserDefaults.standard

    @Published var engineRaw: String = UserDefaults.standard.string(forKey: "engine") ?? "soniox" {
        didSet { Self.ud.set(engineRaw, forKey: "engine") }
    }
    @Published var langA: String = UserDefaults.standard.string(forKey: "langA") ?? "vi" {
        didSet { Self.ud.set(langA, forKey: "langA") }
    }
    @Published var langB: String = UserDefaults.standard.string(forKey: "langB") ?? "ja" {
        didSet { Self.ud.set(langB, forKey: "langB") }
    }
    @Published var qwenRegionRaw: String = UserDefaults.standard.string(forKey: "qwenRegion") ?? "intl" {
        didSet { Self.ud.set(qwenRegionRaw, forKey: "qwenRegion") }
    }
    @Published var qwenModel: String = UserDefaults.standard.string(forKey: "qwenModel") ?? "qwen3.7-plus" {
        didSet { Self.ud.set(qwenModel, forKey: "qwenModel") }
    }
    @Published var showFurigana: Bool = UserDefaults.standard.object(forKey: "showFurigana") as? Bool ?? true {
        didSet { Self.ud.set(showFurigana, forKey: "showFurigana") }
    }
    @Published var showHiraganaLine: Bool = UserDefaults.standard.object(forKey: "showHiraganaLine") as? Bool ?? false {
        didSet { Self.ud.set(showHiraganaLine, forKey: "showHiraganaLine") }
    }
    @Published var textScale: Double = UserDefaults.standard.object(forKey: "textScale") as? Double ?? 1.0 {
        didSet { Self.ud.set(textScale, forKey: "textScale") }
    }
    /// Offline: "apple" (Apple Translation, nhanh), "gemma" (TranslateGemma 4B, sát nghĩa)
    /// hoặc "hybrid" (Apple hiện ngay, TranslateGemma thay bằng bản sát nghĩa).
    @Published var offlineTranslator: String = UserDefaults.standard.string(forKey: "offlineTranslator") ?? "apple" {
        didSet { Self.ud.set(offlineTranslator, forKey: "offlineTranslator") }
    }
    /// Offline: mức nhận dạng "accurate" (beam 5) / "balanced" (beam 2) / "fast" (greedy, rút gọn ngữ cảnh âm thanh).
    @Published var offlineQuality: String = UserDefaults.standard.string(forKey: "offlineQuality") ?? "balanced" {
        didSet { Self.ud.set(offlineQuality, forKey: "offlineQuality") }
    }
    /// Từ khoá riêng (tên người, thuật ngữ) — cách nhau bởi dấu phẩy hoặc xuống dòng.
    @Published var customTerms: String = UserDefaults.standard.string(forKey: "customTerms") ?? "" {
        didSet { Self.ud.set(customTerms, forKey: "customTerms") }
    }
    /// Những cài đặt quyết định bộ mô hình offline; giống nhau ⇒ dùng lại mô hình đã nạp.
    var offlineSignature: String {
        "\(langA)|\(langB)|\(offlineTranslator)|\(offlineQuality)|\(customTermList.joined(separator: ","))"
    }
    /// Danh sách từ khoá đã tách, bỏ trùng, tối đa 50 từ.
    var customTermList: [String] {
        var seen = Set<String>()
        return customTerms
            .split(whereSeparator: { ",，、\n;".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(50).map { $0 }
    }

    @Published var sonioxKey: String = Keychain.get("soniox") {
        didSet { Keychain.set(sonioxKey.trimmingCharacters(in: .whitespacesAndNewlines), for: "soniox") }
    }
    @Published var qwenKey: String = Keychain.get("qwen") {
        didSet { Keychain.set(qwenKey.trimmingCharacters(in: .whitespacesAndNewlines), for: "qwen") }
    }

    var engine: EngineKind {
        switch engineRaw {
        case "qwen": return .qwen
        case "offline": return .local
        default: return .soniox
        }
    }
    var qwenRegion: QwenRegion { qwenRegionRaw == "cn" ? .chinaMainland : .international }

    var hasKeyForEngine: Bool {
        switch engine {
        case .soniox: return !sonioxKey.isEmpty
        case .qwen: return !qwenKey.isEmpty
        case .local: return true
        }
    }

    static var historyDir: String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("history", isDirectory: true).path
    }

    func makeConfig() -> TranslatorConfig {
        TranslatorConfig(
            engine: engine,
            sonioxApiKey: sonioxKey,
            qwenApiKey: qwenKey,
            qwenRegion: qwenRegion,
            qwenTranslateModel: qwenModel,
            langA: langA,
            langB: langB,
            historyDir: Self.historyDir
        )
    }

    /// Chuỗi nhận dạng cấu hình: đổi engine/ngôn ngữ/key ⇒ phải tạo hội thoại mới.
    var configSignature: String {
        "\(engineRaw)|\(langA)|\(langB)|\(qwenRegionRaw)|\(qwenModel)|\(offlineTranslator)|\(offlineQuality)|\(customTerms.hashValue)|\(sonioxKey.hashValue)|\(qwenKey.hashValue)"
    }
}

enum Lang {
    static let all: [Language] = supportedLanguages()

    static func name(_ code: String) -> String {
        all.first { $0.code == code }?.name ?? code.uppercased()
    }

    static func flag(_ code: String) -> String {
        switch code {
        case "vi": return "🇻🇳"
        case "ja": return "🇯🇵"
        case "en": return "🇬🇧"
        case "zh": return "🇨🇳"
        case "ko": return "🇰🇷"
        case "th": return "🇹🇭"
        case "id": return "🇮🇩"
        case "ms": return "🇲🇾"
        case "tl": return "🇵🇭"
        case "fr": return "🇫🇷"
        case "de": return "🇩🇪"
        case "es": return "🇪🇸"
        case "pt": return "🇵🇹"
        case "it": return "🇮🇹"
        case "ru": return "🇷🇺"
        case "hi": return "🇮🇳"
        default: return "🌐"
        }
    }
}
