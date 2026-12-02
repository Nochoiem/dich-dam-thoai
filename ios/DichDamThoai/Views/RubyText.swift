import SwiftUI

/// Bố cục dòng chảy: xếp các ô từ trái sang phải, hết chỗ thì xuống dòng.
struct FlowLayout: Layout {
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxW {
                y += lineH + lineSpacing
                x = 0
                lineH = 0
            }
            x += s.width
            lineH = max(lineH, s.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, maxW), height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = bounds.width
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxW {
                y += lineH + lineSpacing
                x = 0
                lineH = 0
            }
            v.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading, proposal: .unspecified)
            x += s.width
            lineH = max(lineH, s.height)
        }
    }
}

/// Một ô hiển thị: chữ chính + (tuỳ chọn) furigana phía trên.
private struct RubyUnit: Identifiable {
    let id: Int
    let surface: String
    let reading: String?
    let partial: Bool
}

/// Hiển thị tiếng Nhật kèm furigana (hiragana trên kanji).
/// `final` là phần đã chốt, `partial` là phần đang nhận dạng (màu nhạt).
struct RubyText: View {
    let final: [RubySegment]
    let partial: [RubySegment]
    var fontSize: CGFloat = 20
    var weight: Font.Weight = .regular
    var color: Color = .primary
    var showReading: Bool = true

    var body: some View {
        FlowLayout {
            ForEach(units) { u in
                VStack(spacing: 0) {
                    Text(showReading ? (u.reading ?? " ") : "")
                        .font(.system(size: fontSize * 0.5))
                        .foregroundStyle(u.partial ? Color.secondary : color.opacity(0.75))
                        .opacity(u.reading == nil ? 0 : 1)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(height: showReading ? fontSize * 0.62 : 0)
                    Text(u.surface)
                        .font(.system(size: fontSize, weight: weight))
                        .foregroundStyle(u.partial ? Color.secondary : color)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .textSelection(.enabled)
    }

    /// Tách đoạn không có furigana thành từng ký tự CJK / từng từ Latin để xuống dòng đẹp.
    private var units: [RubyUnit] {
        var out: [RubyUnit] = []
        var n = 0
        func add(_ segs: [RubySegment], partial: Bool) {
            for seg in segs {
                if let r = seg.reading {
                    out.append(RubyUnit(id: n, surface: seg.surface, reading: r, partial: partial)); n += 1
                    continue
                }
                var word = ""
                for ch in seg.surface {
                    if ch.isASCII && !ch.isWhitespace {
                        word.append(ch)
                    } else {
                        if !word.isEmpty {
                            out.append(RubyUnit(id: n, surface: word, reading: nil, partial: partial)); n += 1
                            word = ""
                        }
                        out.append(RubyUnit(id: n, surface: String(ch), reading: nil, partial: partial)); n += 1
                    }
                }
                if !word.isEmpty {
                    out.append(RubyUnit(id: n, surface: word, reading: nil, partial: partial)); n += 1
                }
            }
        }
        add(final, partial: false)
        add(partial, partial: true)
        return out
    }
}

/// Văn bản thường (không phải tiếng Nhật): phần chốt + phần tạm màu nhạt.
struct PlainLiveText: View {
    let final: String
    let partial: String
    var fontSize: CGFloat = 20
    var weight: Font.Weight = .regular
    var color: Color = .primary

    var body: some View {
        (Text(final).foregroundStyle(color) + Text(partial).foregroundStyle(Color.secondary))
            .font(.system(size: fontSize, weight: weight))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}
