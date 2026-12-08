import Foundation
import SwiftUI
import UIKit

/// Cầu nối: Rust gọi về (luồng nền) → chuyển sang main thread.
final class ListenerBridge: TranslatorListener, @unchecked Sendable {
    weak var model: ConversationModel?

    func onStatus(status: SessionStatus) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.model?.apply(status: status) } }
    }

    func onTurn(turn: TurnView) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.model?.apply(turn: turn) } }
    }

    func onError(message: String) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.model?.errorMessage = message } }
    }
}

/// Bọc bộ máy offline để chuyển qua Task (OfflineEngine tự đảm bảo an toàn luồng).
struct EngineBox: @unchecked Sendable { let obj: AnyObject }

@MainActor
final class ConversationModel: ObservableObject {
    @Published private(set) var turns: [TurnView] = []
    @Published private(set) var status: SessionStatus = .idle
    @Published var errorMessage: String?
    /// Đang nạp mô hình offline (vài giây lần đầu).
    @Published private(set) var preparing = false
    @Published private(set) var isOffline = false

    private var translator: Translator?
    /// OfflineEngine (iOS 26+); để kiểu AnyObject cho app vẫn chạy được trên iOS 17.
    private var offline: AnyObject?
    /// `offlineSignature` của bộ mô hình đang giữ trong `offline`.
    private var offlineSig = ""
    /// Đang nạp mô hình offline (chạy nền) cho `loadSig`.
    private var loadTask: Task<EngineBox, Error>?
    private var loadSig = ""
    private var signature = ""
    private let mic = MicCapture()
    private let bridge = ListenerBridge()

    init() {
        bridge.model = self
    }

    var isActive: Bool { status != .idle || preparing }

    var visibleTurns: [TurnView] { turns.filter { !$0.empty } }

    func apply(status: SessionStatus) {
        self.status = status
        if status == .idle {
            mic.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func apply(turn: TurnView) {
        if let i = turns.firstIndex(where: { $0.id == turn.id }) {
            turns[i] = turn
        } else {
            turns.append(turn)
        }
    }

    /// Bấm mic: đang nghe ⇒ dừng; đang nghỉ ⇒ nghe tiếp (cùng hội thoại nếu cài đặt không đổi).
    func toggle(settings: AppSettings) async {
        if isActive {
            stop()
            return
        }
        guard settings.hasKeyForEngine else {
            errorMessage = "Chưa nhập API key. Vào Cài đặt để nhập."
            return
        }
        guard await MicCapture.requestPermission() else {
            errorMessage = "App chưa được cấp quyền micro. Vào Cài đặt iPhone → Dịch Đàm Thoại → bật Micro."
            return
        }
        do {
            if translator == nil || signature != settings.configSignature {
                newConversation()
                translator = try Translator(config: settings.makeConfig(), listener: bridge)
                signature = settings.configSignature
            }
            guard let translator else { return }
            isOffline = settings.engine == .local
            if settings.engine == .local {
                guard #available(iOS 26.0, *) else {
                    errorMessage = "Chế độ offline cần iOS 26 trở lên."
                    return
                }
                let engine = try await offlineEngine(settings: settings)
                engine.bind(translator)
                try translator.start()
                mic.onChunk = { [weak engine] data in engine?.push(data) }
            } else {
                try translator.start()
                mic.onChunk = { [weak translator] data in translator?.pushAudio(pcm: data) }
            }
            try mic.start()
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            mic.stop()
            translator?.stop()
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        mic.stop()
        if #available(iOS 26.0, *), let engine = offline as? OfflineEngine {
            let t = translator
            Task {
                await engine.finish()
                t?.stop()
            }
        } else {
            translator?.stop()
        }
    }

    /// Offline: câu bị nhận nhầm ngôn ngữ → nhận dạng lại bằng ngôn ngữ kia và dịch lại.
    func swapLanguage(_ turn: TurnView) {
        if #available(iOS 26.0, *), let engine = offline as? OfflineEngine {
            engine.swapLanguage(turnId: turn.id, currentLang: turn.lang)
        }
    }

    /// Nạp sẵn mô hình offline ở nền (khi mở app / đóng Cài đặt) để bấm Bắt đầu là nghe ngay.
    /// Thiếu mô hình hay gói dịch thì bỏ qua lặng lẽ — lỗi sẽ được báo khi bấm Bắt đầu.
    func preloadOffline(settings: AppSettings) {
        guard !isActive else { return }
        guard settings.engine == .local else {
            // Dùng Soniox/Qwen ⇒ trả lại RAM của mô hình offline.
            offline = nil
            offlineSig = ""
            loadSig = ""
            loadTask = nil
            return
        }
        guard #available(iOS 26.0, *) else { return }
        let sig = settings.offlineSignature
        if offline != nil, offlineSig == sig { return }
        if loadTask != nil, loadSig == sig { return }
        startOfflineLoad(settings: settings, sig: sig)
    }

    /// Bộ máy offline đúng cài đặt hiện tại: dùng lại cái đã nạp, chờ cái đang nạp, hoặc nạp mới.
    @available(iOS 26.0, *)
    private func offlineEngine(settings: AppSettings) async throws -> OfflineEngine {
        let sig = settings.offlineSignature
        if offlineSig == sig, let e = offline as? OfflineEngine { return e }
        if loadTask == nil || loadSig != sig { startOfflineLoad(settings: settings, sig: sig) }
        guard let task = loadTask else { throw OfflineError("Không nạp được mô hình offline.") }
        preparing = true
        defer { preparing = false }
        let box = try await task.value
        if offlineSig != sig, loadSig == sig { adopt(box, sig: sig) }
        guard offlineSig == sig, let e = offline as? OfflineEngine else {
            throw OfflineError("Cài đặt vừa thay đổi, hãy bấm lại.")
        }
        return e
    }

    @available(iOS 26.0, *)
    private func startOfflineLoad(settings: AppSettings, sig: String) {
        // Bỏ bộ cũ trước để không giữ 2 bộ mô hình cùng lúc (tránh hết RAM).
        offline = nil
        offlineSig = ""
        loadSig = sig
        let langA = settings.langA, langB = settings.langB
        let mode = settings.offlineTranslator, quality = settings.offlineQuality
        let terms = settings.customTermList
        let task = Task<EngineBox, Error> {
            EngineBox(obj: try await OfflineEngine.make(langA: langA, langB: langB, translatorMode: mode,
                                                        quality: quality, customTerms: terms))
        }
        loadTask = task
        Task { [weak self] in
            let result = await task.result
            guard let self, self.loadSig == sig else { return }
            self.loadTask = nil
            if case .success(let box) = result, self.offlineSig != sig { self.adopt(box, sig: sig) }
        }
    }

    /// Nhận bộ máy vừa nạp xong làm bộ máy hiện tại.
    @available(iOS 26.0, *)
    private func adopt(_ box: EngineBox, sig: String) {
        guard let engine = box.obj as? OfflineEngine else { return }
        engine.onError = { [weak self] msg in
            DispatchQueue.main.async { self?.errorMessage = msg }
        }
        offline = engine
        offlineSig = sig
    }

    /// Bắt đầu cuộc hội thoại mới (cuộc cũ đã được lưu vào Lịch sử).
    func newConversation() {
        if isActive { stop() }
        // Giữ nguyên mô hình offline đã nạp — cuộc mới chỉ gắn lõi Rust mới vào.
        translator = nil
        signature = ""
        turns = []
    }
}
