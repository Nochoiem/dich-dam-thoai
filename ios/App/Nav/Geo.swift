import CoreLocation
import Foundation

struct Coord: Codable, Equatable {
    var lat: Double
    var lon: Double
    init(_ lat: Double, _ lon: Double) { self.lat = lat; self.lon = lon }
    init(_ c: CLLocationCoordinate2D) { lat = c.latitude; lon = c.longitude }
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

struct Point: Equatable { var x: Double; var y: Double }

enum Geo {
    static let metersPerDegree = 111_320.0

    /// Mặt phẳng tính bằng mét quanh `origin`: x về đông, y về bắc. Đủ chính xác trong vài chục km.
    static func local(_ c: Coord, _ origin: Coord) -> Point {
        Point(x: (c.lon - origin.lon) * metersPerDegree * cos(origin.lat * .pi / 180), y: (c.lat - origin.lat) * metersPerDegree)
    }

    static func distance(_ a: Coord, _ b: Coord) -> Double {
        let p = local(b, a)
        return hypot(p.x, p.y)
    }

    /// Hướng từ a tới b, độ, 0 là bắc, theo chiều kim đồng hồ.
    static func bearing(_ a: Coord, _ b: Coord) -> Double {
        let p = local(b, a)
        return normalize(atan2(p.x, p.y) * 180 / .pi)
    }

    static func normalize(_ degrees: Double) -> Double {
        let d = degrees.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    /// Chênh lệch có dấu từ a tới b, trong (-180, 180].
    static func turn(_ a: Double, _ b: Double) -> Double {
        let d = normalize(b - a)
        return d > 180 ? d - 360 : d
    }

    static func interpolate(_ a: Coord, _ b: Coord, _ t: Double) -> Coord {
        Coord(a.lat + (b.lat - a.lat) * t, a.lon + (b.lon - a.lon) * t)
    }

    /// Điểm gần p nhất trên đoạn ab: tỉ lệ dọc đoạn và khoảng cách.
    static func project(_ p: Coord, _ a: Coord, _ b: Coord) -> (t: Double, distance: Double) {
        let pa = local(a, p), pb = local(b, p)
        let dx = pb.x - pa.x, dy = pb.y - pa.y
        let length2 = dx * dx + dy * dy
        let t = length2 > 0 ? min(1, max(0, -(pa.x * dx + pa.y * dy) / length2)) : 0
        return (t, hypot(pa.x + dx * t, pa.y + dy * t))
    }

    static func decodePolyline(_ text: String, precision: Double = 1e6) -> [Coord] {
        var out: [Coord] = []
        var lat = 0, lon = 0
        let bytes = Array(text.utf8)
        var i = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count, shift < 60 {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : result >> 1 }
                shift += 5
            }
            return nil
        }
        while let a = next(), let b = next() {
            lat += a
            lon += b
            out.append(Coord(Double(lat) / precision, Double(lon) / precision))
        }
        return out
    }

    static func encodePolyline(_ coords: [Coord], precision: Double = 1e6) -> String {
        var out = ""
        var lat = 0, lon = 0
        func put(_ value: Int) {
            var v = value < 0 ? ~(value << 1) : value << 1
            while v >= 0x20 {
                out.unicodeScalars.append(UnicodeScalar(UInt8((v & 0x1F) | 0x20) + 63))
                v >>= 5
            }
            out.unicodeScalars.append(UnicodeScalar(UInt8(v) + 63))
        }
        for c in coords {
            let a = Int((c.lat * precision).rounded()), b = Int((c.lon * precision).rounded())
            put(a - lat)
            put(b - lon)
            lat = a
            lon = b
        }
        return out
    }
}

/// Đường gấp khúc có sẵn quãng đường cộng dồn.
struct Line {
    let points: [Coord]
    let along: [Double]
    var length: Double { along.last ?? 0 }

    init(_ points: [Coord]) {
        self.points = points
        var sum = 0.0
        var along: [Double] = points.isEmpty ? [] : [0]
        for i in points.indices.dropFirst() {
            sum += Geo.distance(points[i - 1], points[i])
            along.append(sum)
        }
        self.along = along
    }

    /// Đoạn chứa quãng đường d.
    func segment(at d: Double) -> Int {
        var low = 0, high = max(0, points.count - 2)
        while low < high {
            let mid = (low + high + 1) / 2
            if along[mid] <= d { low = mid } else { high = mid - 1 }
        }
        return low
    }

    func coord(at d: Double) -> Coord {
        guard points.count > 1 else { return points.first ?? Coord(0, 0) }
        let i = segment(at: d), span = along[i + 1] - along[i]
        return Geo.interpolate(points[i], points[i + 1], span > 0 ? min(1, max(0, (d - along[i]) / span)) : 0)
    }

    /// Hướng đi quanh d, lấy trên vài mét để không giật ở các điểm sát nhau.
    func bearing(at d: Double, span: Double = 12) -> Double {
        Geo.bearing(coord(at: max(0, d - 2)), coord(at: min(length, d + span)))
    }

    struct Snap { let along: Double; let distance: Double }

    /// `course`: hướng đang chạy; bỏ qua đoạn ngược chiều, để không nhảy sang làn về của đường đôi trước khi quay đầu.
    func snap(_ p: Coord, from: Double = 0, to: Double = .infinity, course: Double? = nil) -> Snap? {
        guard points.count > 1 else { return nil }
        var best: Snap?
        var i = segment(at: max(0, from))
        while i < points.count - 1, along[i] <= to {
            if let course, along[i + 1] - along[i] > 0.5, abs(Geo.turn(course, Geo.bearing(points[i], points[i + 1]))) > 110 { i += 1; continue }
            let (t, d) = Geo.project(p, points[i], points[i + 1])
            if d < (best?.distance ?? .infinity) { best = Snap(along: along[i] + (along[i + 1] - along[i]) * t, distance: d) }
            i += 1
        }
        return best
    }

    func slice(_ from: Double, _ to: Double) -> [Coord] {
        guard points.count > 1, to > from else { return [] }
        let a = max(0, from), b = min(length, to)
        guard b > a else { return [] }
        return [coord(at: a)] + zip(points, along).filter { $0.1 > a && $0.1 < b }.map(\.0) + [coord(at: b)]
    }
}
