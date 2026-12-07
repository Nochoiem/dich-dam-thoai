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
                if offline == nil {
                    preparing = true
                    defer { preparing = false }
                    let engine = try await OfflineEngine.make(
                        translator: translator, langA: settings.langA, langB: settings.langB,
                        translatorMode: settings.offlineTranslator, quality: settings.offlineQuality,
                        customTerms: settings.customTermList)
                    engine.onError = { [weak self] msg in
                        DispatchQueue.main.async { self?.errorMessage = msg }
                    }
                    offline = engine
                }
                guard let engine = offline as? OfflineEngine else { return }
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

    /// Bắt đầu cuộc hội thoại mới (cuộc cũ đã được lưu vào Lịch sử).
    func newConversation() {
        if isActive { stop() }
        offline = nil
        translator = nil
        signature = ""
        turns = []
    }
}
