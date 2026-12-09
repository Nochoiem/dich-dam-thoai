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

    private var translator: Translator?
    private var signature = ""
    private let mic = MicCapture()
    private let bridge = ListenerBridge()

    init() {
        bridge.model = self
    }

    var isActive: Bool { status != .idle }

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
            try translator.start()
            mic.onChunk = { [weak translator] data in translator?.pushAudio(pcm: data) }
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
        translator?.stop()
    }

    /// Bắt đầu cuộc hội thoại mới (cuộc cũ đã được lưu vào Lịch sử).
    func newConversation() {
        if isActive { stop() }
        translator = nil
        signature = ""
        turns = []
    }
}
