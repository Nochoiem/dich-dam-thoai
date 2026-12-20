import AVFoundation

@MainActor
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let voice = Voice.best()
    var enabled = true

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    static func best() -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "vi-VN" }.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: "vi-VN")
    }

    func say(_ items: [Speech]) {
        guard enabled, !items.isEmpty else { return }
        // Câu khẩn (tới chỗ rẽ, đến nơi) cắt ngang câu thường đang đọc.
        if items.contains(where: \.urgent), synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .word) }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? session.setActive(true)
        for item in items.sorted(by: { $0.urgent && !$1.urgent }) {
            // Giọng Việt đọc kanji rất tệ: chuyển sang romaji trước.
            let utterance = AVSpeechUtterance(string: BandText.containsCJK(item.text) ? readable(item.text) : item.text)
            utterance.voice = voice
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
            synthesizer.speak(utterance)
        }
    }

    private func readable(_ text: String) -> String {
        text.split(separator: " ").map { BandText.containsCJK(String($0)) ? BandText.romaji(String($0)) : String($0) }.joined(separator: " ")
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { release() }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { release() }

    private nonisolated func release() {
        Task { @MainActor in
            guard !self.synthesizer.isSpeaking else { return }
            // Trả âm lượng lại cho nhạc đang phát.
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
