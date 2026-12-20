import Foundation

enum RouteMath {
    /// Douglas-Peucker trên mặt phẳng mét.
    static func simplify(_ points: [Coord], tolerance: Double) -> [Coord] {
        guard points.count > 2, let origin = points.first else { return points }
        let flat = points.map { Geo.local($0, origin) }
        return keep(flat, tolerance).enumerated().filter(\.element).map { points[$0.offset] }
    }

    static func simplify(_ points: [Point], tolerance: Double) -> [Point] {
        guard points.count > 2 else { return points }
        return zip(points, keep(points, tolerance)).filter(\.1).map(\.0)
    }

    private static func keep(_ p: [Point], _ tolerance: Double) -> [Bool] {
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true
        keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let dx = p[b].x - p[a].x, dy = p[b].y - p[a].y, length = hypot(dx, dy)
            var worst = 0.0, at = a
            for i in (a + 1)..<b {
                let d = length > 0 ? abs(dy * (p[i].x - p[a].x) - dx * (p[i].y - p[a].y)) / length : hypot(p[i].x - p[a].x, p[i].y - p[a].y)
                if d > worst { worst = d; at = i }
            }
            if worst > tolerance { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return keep
    }

    /// Cắt đoạn thẳng theo khung (Liang-Barsky).
    static func clip(_ a: Point, _ b: Point, minX: Double, minY: Double, maxX: Double, maxY: Double) -> (Point, Point)? {
        var t0 = 0.0, t1 = 1.0
        let dx = b.x - a.x, dy = b.y - a.y
        for (p, q) in [(-dx, a.x - minX), (dx, maxX - a.x), (-dy, a.y - minY), (dy, maxY - a.y)] {
            if p == 0 { if q < 0 { return nil } else { continue } }
            let r = q / p
            if p < 0 { if r > t1 { return nil }; t0 = max(t0, r) } else { if r < t0 { return nil }; t1 = min(t1, r) }
        }
        return (Point(x: a.x + dx * t0, y: a.y + dy * t0), Point(x: a.x + dx * t1, y: a.y + dy * t1))
    }
}

/// Vẽ bản đồ cho vòng: hướng đi luôn ở trên. Vòng không có canvas nên mỗi đoạn là [x, y, dài, góc, loại].
enum BandMap {
    static let width = 336.0, height = 236.0
    static let me = Point(x: 168, y: 176)
    static let maxSegments = 48, maxRoute = 20
    private static let inset = 8.0

    /// Nhìn xa hơn khi chạy nhanh, gần lại khi sắp tới chỗ rẽ.
    static func metersAhead(speed: Double, toTurn: Double?) -> Double {
        let bySpeed = min(700, max(160, speed * 18))
        guard let toTurn, toTurn * 1.35 < bySpeed else { return bySpeed }
        return max(110, toTurn * 1.35)
    }

    static func segments(at position: Coord, heading: Double, metersAhead: Double, route: [Coord], roads: [Road]) -> [Int] {
        let scale = me.y / metersAhead
        let angle = heading * .pi / 180, sine = sin(angle), cosine = cos(angle)
        func screen(_ c: Coord) -> Point {
            let p = Geo.local(c, position)
            return Point(x: me.x + (p.x * cosine - p.y * sine) * scale, y: me.y - (p.x * sine + p.y * cosine) * scale)
        }
        func pieces(_ line: [Coord], kind: Int) -> [(distance: Double, data: [Int])] {
            let points = RouteMath.simplify(line.map(screen), tolerance: kind == 2 ? 1.5 : 2.5)
            return zip(points, points.dropFirst()).compactMap { a, b in
                guard let (p, q) = RouteMath.clip(a, b, minX: inset, minY: inset, maxX: width - inset, maxY: height - inset) else { return nil }
                let length = hypot(q.x - p.x, q.y - p.y)
                guard length >= 4 else { return nil }
                var degrees = Int((atan2(q.y - p.y, q.x - p.x) * 180 / .pi).rounded())
                // Đoạn thẳng không phân biệt hai đầu: giữ góc trong [-90, 90) cho ổn định.
                if degrees >= 90 { degrees -= 180 } else if degrees < -90 { degrees += 180 }
                let mid = Point(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
                let data = [Int(mid.x.rounded()), Int(mid.y.rounded()), Int(length.rounded()), degrees, kind]
                return (hypot(mid.x - me.x, mid.y - me.y), data)
            }
        }
        let path = pieces(route, kind: 2).prefix(maxRoute)
        // Đường lớn được ưu tiên như thể gần hơn 60 điểm ảnh.
        var around: [(distance: Double, data: [Int])] = []
        for road in roads {
            let bonus: Double = road.major ? 60 : 0
            for piece in pieces(road.points, kind: road.major ? 1 : 0) { around.append((piece.distance - bonus, piece.data)) }
        }
        around.sort { $0.distance < $1.distance }
        let kept = around.prefix(maxSegments - path.count)
        // Đường nhỏ trước, đường lớn sau, tuyến đang đi trên cùng.
        var out: [Int] = []
        for kind in 0...1 { for piece in kept where piece.data[4] == kind { out += piece.data } }
        for piece in path { out += piece.data }
        return out
    }
}
