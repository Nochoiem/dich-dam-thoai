import SwiftUI

/// Một lượt nói: câu gốc (nhỏ) + bản dịch (to, để người kia đọc).
/// Người nói ngôn ngữ A nằm bên trái, ngôn ngữ B bên phải.
struct TurnBubble: View {
    let turn: TurnView
    @EnvironmentObject var settings: AppSettings

    private var isLeft: Bool { turn.side != .b }
    private var tint: Color {
        switch turn.side {
        case .a: return .blue
        case .b: return .green
        case .other: return .gray
        }
    }
    private var base: CGFloat { 17 * settings.textScale }

    var body: some View {
        HStack {
            if !isLeft { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 8) {
                // Nhãn ngôn ngữ đã nhận diện
                HStack(spacing: 4) {
                    Text("\(Lang.flag(turn.lang)) \(Lang.name(turn.lang))")
                    if !turn.targetLang.isEmpty {
                        Image(systemName: "arrow.right")
                        Text("\(Lang.flag(turn.targetLang)) \(Lang.name(turn.targetLang))")
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)

                // Câu gốc
                textBlock(lang: turn.lang,
                          final: turn.original, partial: turn.originalPartial,
                          ruby: turn.originalRuby, partialRuby: turn.originalPartialRuby,
                          hiragana: turn.originalHiragana,
                          size: base, weight: .regular, color: .secondary)

                if !(turn.translation.isEmpty && turn.translationPartial.isEmpty) {
                    Divider()
                    // Bản dịch
                    textBlock(lang: turn.targetLang,
                              final: turn.translation, partial: turn.translationPartial,
                              ruby: turn.translationRuby, partialRuby: turn.translationPartialRuby,
                              hiragana: turn.translationHiragana,
                              size: base * 1.3, weight: .semibold, color: .primary)
                }
            }
            .padding(12)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(tint.opacity(turn.closed ? 0.25 : 0.6), lineWidth: 1))
            if isLeft { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder
    private func textBlock(lang: String, final: String, partial: String,
                           ruby: [RubySegment], partialRuby: [RubySegment], hiragana: String,
                           size: CGFloat, weight: Font.Weight, color: Color) -> some View {
        if lang == "ja" {
            VStack(alignment: .leading, spacing: 4) {
                RubyText(final: ruby, partial: partialRuby,
                         fontSize: size, weight: weight, color: color,
                         showReading: settings.showFurigana)
                if settings.showHiraganaLine, !hiragana.isEmpty {
                    Text(hiragana)
                        .font(.system(size: size * 0.75))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        } else {
            PlainLiveText(final: final, partial: partial, fontSize: size, weight: weight, color: color)
        }
    }
}
