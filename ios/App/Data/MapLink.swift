import Foundation

/// Lấy toạ độ từ link chia sẻ của Google Maps, Apple Maps, hoặc "10.77, 106.69" dán thẳng.
enum MapLink {
    static func looksLike(_ text: String) -> Bool { text.contains("http") || coordinates(in: text) != nil }

    static func resolve(_ text: String) async -> Place? {
        if let c = coordinates(in: text) { return place(c, name(in: text)) }
        guard let range = text.range(of: #"https?://\S+"#, options: .regularExpression), let url = URL(string: String(text[range])) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        let final = response.url?.absoluteString ?? ""
        if let c = coordinates(in: final) { return place(c, name(in: final)) }
        if let c = coordinates(in: String(decoding: data.prefix(400_000), as: UTF8.self), strict: true) { return place(c, name(in: final)) }
        return nil
    }

    /// `strict` chỉ nhận ghim (!3d!4d), vì thân trang có nhiều số khác.
    static func coordinates(in raw: String, strict: Bool = false) -> Coord? {
        let text = raw.removingPercentEncoding ?? raw
        let number = #"(-?\d{1,3}\.\d{3,})"#
        var patterns = ["!3d\(number)!4d\(number)"]
        if !strict {
            patterns += ["[?&](?:q|ll|daddr|destination|query|coordinate)=(?:loc:)?\(number), ?\(number)", "@\(number),\(number)", "^\\s*\(number)\\s*,\\s*\(number)\\s*$"]
        }
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
                  let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text),
                  let lat = Double(text[a]), let lon = Double(text[b]), abs(lat) <= 90, abs(lon) <= 180 else { continue }
            return Coord(lat, lon)
        }
        return nil
    }

    private static func name(in raw: String) -> String {
        guard let range = raw.range(of: #"/place/[^/@?]+"#, options: .regularExpression) else { return "Điểm đã chọn" }
        let part = raw[range].dropFirst(7).replacingOccurrences(of: "+", with: " ")
        return part.removingPercentEncoding ?? part
    }

    private static func place(_ c: Coord, _ name: String) -> Place {
        Place(name: name, detail: String(format: "%.5f, %.5f", c.lat, c.lon), lat: c.lat, lon: c.lon)
    }
}
