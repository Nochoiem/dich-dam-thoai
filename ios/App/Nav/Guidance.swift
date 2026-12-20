import Foundation

enum Format {
    static func distance(_ m: Double) -> String {
        if m < 20 { return "\(Int((m / 5).rounded()) * 5) m" }
        if m < 1000 { return "\(Int((m / 10).rounded()) * 10) m" }
        return m < 20_000 ? String(format: "%.1f km", m / 1000).replacingOccurrences(of: ".", with: ",") : "\(Int((m / 1000).rounded())) km"
    }

    static func spoken(_ m: Double) -> String {
        if m < 1000 { return "\(m < 100 ? Int((m / 10).rounded()) * 10 : Int((m / 50).rounded()) * 50) mét" }
        let km = (m / 100).rounded() / 10
        return km == km.rounded() ? "\(Int(km)) ki lô mét" : String(format: "%.1f", km).replacingOccurrences(of: ".", with: " phẩy ") + " ki lô mét"
    }

    static func duration(_ s: Double) -> String {
        let minutes = max(1, Int((s / 60).rounded()))
        return minutes < 60 ? "\(minutes) phút" : "\(minutes / 60) giờ \(minutes % 60) phút"
    }

    static func clock(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

/// Một lần định vị, không phụ thuộc CoreLocation để test và mô phỏng.
struct Fix {
    var coord: Coord
    var speed: Double = 0
    var course: Double?
    var accuracy: Double = 5
    var time = Date()
}

/// Bám vị trí theo tuyến. Không tự ý nhảy sang khúc khác của tuyến khi tuyến đi qua cùng chỗ hai lần.
struct RouteTracker {
    let line: Line
    private(set) var along = 0.0
    private(set) var offset = 0.0
    private(set) var started = false
    private var offSince: Date?
    private var wrongSince: Date?

    init(_ line: Line) { self.line = line }

    /// Trả về true khi cần tính lại đường.
    mutating func update(_ fix: Fix) -> Bool {
        let tolerance = max(35, min(80, fix.accuracy * 1.5))
        let course = fix.speed > 2.5 ? fix.course : nil
        let from = along - 60, to = along + max(250, fix.speed * 15)
        var near = line.snap(fix.coord, from: from, to: to, course: course)
        if (near?.distance ?? .infinity) > tolerance { near = line.snap(fix.coord, from: from, to: to) }
        var found = near
        if !started || (near?.distance ?? .infinity) > tolerance {
            if let any = line.snap(fix.coord), any.distance < tolerance, any.distance + 15 < (near?.distance ?? .infinity) { found = any }
        }
        guard let found else { return false }
        offset = found.distance
        if found.distance <= tolerance {
            offSince = nil
            started = true
            along = max(found.along, along - 60)
            // Đi ngược chiều tuyến cũng là lạc.
            if let course = fix.course, fix.speed > 2.5, abs(Geo.turn(course, line.bearing(at: along))) > 130 {
                let since = wrongSince ?? fix.time
                wrongSince = since
                return fix.time.timeIntervalSince(since) > 8
            }
            wrongSince = nil
            return false
        }
        guard fix.accuracy < 60 else { return false }
        let since = offSince ?? fix.time
        offSince = since
        return fix.time.timeIntervalSince(since) > 4
    }
}

struct Speech: Equatable { var text: String; var urgent = false }

/// Quyết định nói gì, rung gì, hiện cảnh báo nào. Thuần tính toán nên test được.
struct Guidance {
    struct Settings: Codable, Equatable {
        var overspeedTolerance = 5
        /// Dùng khi OpenStreetMap không ghi tốc độ; 0 là không cảnh báo.
        var fallbackLimit = 0
        var announceLimits = true
        var announceHazards = true
        var showLights = true
    }

    struct Output {
        var next: Maneuver?
        var toNext = 0.0
        var following: Maneuver?
        var limit: Int?
        var over = false
        var hazard: Hazard?
        var toHazard = 0.0
        var speech: [Speech] = []
        var buzz = 0
        var arrived = false
        var remaining = 0.0
        var eta = 0.0
    }

    private(set) var plan: RoutePlan
    let length: Double
    private var said: Set<String> = []
    private var warned: Set<Int> = []
    private var overSince: Date?
    private var lastOverVoice = Date.distantPast
    private var lastLimit: Int?

    init(plan: RoutePlan, length: Double) {
        self.plan = plan
        self.length = length
    }

    mutating func setSpeeds(_ speeds: [SpeedSpan]) { plan.speeds = speeds }

    mutating func update(along: Double, fix: Fix, hazards: [Hazard], settings: Settings, muted: Bool = false) -> Output {
        var out = Output()
        out.remaining = max(0, length - along)
        out.eta = length > 0 ? plan.duration * out.remaining / length : 0
        let speed = max(0, fix.speed)

        let ahead = plan.maneuvers.filter { !$0.isPassive && $0.along > along - 5 }
        out.next = ahead.first
        out.following = ahead.dropFirst().first
        if let next = ahead.first {
            let distance = max(0, next.along - along)
            out.toNext = distance
            // Chưa vào tuyến hay đang lạc thì không đọc, và cũng không ghi là đã đọc.
            if !muted { turn(next, following: out.following, distance: distance, speed: speed, &out) }
        }
        // Chỗ rẽ cuối có khi chỉ cách điểm đến vài mét, nên xét đến nơi riêng, sau khi đã tới chỗ rẽ đó.
        if !muted, let stop = ahead.first(where: \.isArrival), stop.along - along < 25,
           !ahead.contains(where: { !$0.isArrival && $0.along < stop.along && $0.along > along + 8 }) { arrival(stop, &out) }
        speedLimit(along: along, speed: speed, time: fix.time, settings: settings, &out)
        hazard(along: along, speed: speed, hazards: hazards, settings: settings, muted: muted, &out)
        return out
    }

    private mutating func turn(_ m: Maneuver, following: Maneuver?, distance: Double, speed: Double, _ out: inout Output) {
        let id = Int(m.along)
        let now = min(120, max(25, speed * 4)), soon = min(400, max(80, speed * 14)), far = min(2000, max(300, speed * 45))
        func once(_ stage: String) -> Bool { said.insert("\(id)-\(stage)").inserted }
        if distance <= now {
            guard once("now") else { return }
            said.formUnion(["\(id)-soon", "\(id)-far"])
            guard !m.isArrival else { return }
            var text = m.spoken
            if let following, following.along - m.along < max(60, speed * 8), !following.isArrival { text += ", rồi \(following.action)" }
            out.speech.append(Speech(text: text, urgent: true))
            out.buzz = 2
        } else if distance <= soon {
            guard once("soon") else { return }
            said.insert("\(id)-far")
            out.speech.append(Speech(text: "Còn \(Format.spoken(distance)), \(m.spoken)"))
            out.buzz = max(out.buzz, 1)
        } else if distance <= far {
            guard once("far") else { return }
            out.speech.append(Speech(text: "Còn \(Format.spoken(distance)), \(m.spoken)"))
        }
    }

    private mutating func arrival(_ m: Maneuver, _ out: inout Output) {
        let last = m.along >= length - 30
        out.arrived = last
        guard said.insert("\(Int(m.along))-arrive").inserted else { return }
        out.speech.append(Speech(text: last ? "Đã đến nơi. \(m.type == 5 ? "Điểm đến ở bên phải." : m.type == 6 ? "Điểm đến ở bên trái." : "")" : "Đã tới điểm dừng.", urgent: true))
        out.buzz = 2
    }

    private mutating func speedLimit(along: Double, speed: Double, time: Date, settings: Settings, _ out: inout Output) {
        guard plan.mode.isMotor else { return }
        let known = plan.limit(at: along)
        out.limit = known ?? (settings.fallbackLimit > 0 ? settings.fallbackLimit : nil)
        if let known {
            if let lastLimit, lastLimit != known, settings.announceLimits { out.speech.append(Speech(text: "Giới hạn tốc độ \(known)")) }
            lastLimit = known
        }
        guard let limit = out.limit, speed * 3.6 > Double(limit + settings.overspeedTolerance) else { overSince = nil; return }
        let since = overSince ?? time
        overSince = since
        guard time.timeIntervalSince(since) >= 2 else { return }
        out.over = true
        if time.timeIntervalSince(lastOverVoice) > 30 {
            lastOverVoice = time
            out.speech.append(Speech(text: "Bạn đang quá tốc độ, giới hạn \(limit)"))
            out.buzz = 2
        }
    }

    private mutating func hazard(along: Double, speed: Double, hazards: [Hazard], settings: Settings, muted: Bool, _ out: inout Output) {
        let reach = min(600, max(120, speed * 16))
        let near = hazards.filter { $0.along > along - 5 && $0.along - along < reach && $0.applies(to: plan.mode) && (settings.showLights || $0.kind != .light) }
            .filter { h in
                // Đèn giao thông và biển thường chỉ hiện khi đã gần, để không che tên đường suốt trong phố.
                h.isSpoken || h.along - along < 120
            }
            .sorted { ($0.along, $0.priority) < ($1.along, $1.priority) }
        // Hiện thứ gần nhất trong nhóm cần báo; không có thì hiện đèn, biển thường.
        guard let shown = near.first(where: \.isSpoken) ?? near.first else { return }
        out.hazard = shown
        out.toHazard = max(0, shown.along - along)
        guard !muted else { return }
        // Mỗi thứ được báo riêng, nên camera phía xa không làm mất cảnh báo đường sắt ngay trước nó.
        for h in near where h.isSpoken && warned.insert(h.id).inserted {
            out.buzz = max(out.buzz, 1)
            if settings.announceHazards {
                out.speech.append(Speech(text: "Phía trước \(Format.spoken(max(20, h.along - along))), \(h.title.lowercasedFirst)"))
            }
        }
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
