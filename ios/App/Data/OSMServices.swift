import Foundation

enum ServiceError: LocalizedError {
    case noRoute(String), offline, busy, bad(Int)
    var errorDescription: String? {
        switch self {
        case .noRoute(let why): return why
        case .offline: return "Không có mạng. Có thể mở lại chuyến đã tải trong mục Chuyến đã lưu."
        case .busy: return "Máy chủ bản đồ đang bận, thử lại sau ít phút."
        case .bad(let code): return "Máy chủ bản đồ báo lỗi \(code)."
        }
    }
}

/// Máy chủ công cộng của FOSSGIS chỉ cho 1 yêu cầu mỗi giây: mọi lượt gọi tới một máy chủ xếp hàng ở đây.
actor RateGate {
    private var next = Date.distantPast
    private let gap: TimeInterval
    init(gap: TimeInterval) { self.gap = gap }
    func pass() async throws {
        let now = Date()
        let start = max(now, next)
        next = start.addingTimeInterval(gap)
        if start > now { try await Task.sleep(nanoseconds: UInt64(start.timeIntervalSince(now) * 1e9)) }
    }
}

enum HTTP {
    static let agent = "BandNav/1.0 (personal navigation app; github.com/Nochoiem)"

    static func send(_ request: URLRequest, gate: RateGate) async throws -> Data {
        try await gate.pass()
        var request = request
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200..<300: return data
            case 429, 502, 503, 504: throw ServiceError.busy
            case 400: throw ServiceError.noRoute(valhallaMessage(data) ?? "Yêu cầu không hợp lệ.")
            default: throw ServiceError.bad(code)
            }
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dataNotAllowed, .timedOut, .cannotConnectToHost].contains(error.code) {
            throw error.code == .timedOut ? ServiceError.busy : ServiceError.offline
        }
    }

    private static func valhallaMessage(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        switch object["error_code"] as? Int {
        case 442, 441: return "Không tìm được đường giữa hai điểm này."
        case 154: return "Quãng đường quá dài cho máy chủ miễn phí."
        case 170, 171: return "Không có đường đi gần điểm đã chọn."
        default: return (object["error"] as? String).map { "Máy chủ tìm đường: \($0)" }
        }
    }
}

struct RouteOptions: Codable, Equatable {
    var avoidHighways = false
    var avoidTolls = false
    /// Xe máy ở Việt Nam không được vào cao tốc; ở Nhật xe trên 125cc thì được.
    var motorbikeOnHighway = false
}

enum Valhalla {
    static let base = URL(string: "https://valhalla1.openstreetmap.de")!
    private static let gate = RateGate(gap: 1.1)

    static func costing(_ mode: TravelMode, _ options: RouteOptions) -> (String, [String: Any]) {
        switch mode {
        case .car:
            return ("auto", ["use_highways": options.avoidHighways ? 0.0 : 1.0, "use_tolls": options.avoidTolls ? 0.0 : 0.5])
        case .motorbike:
            if options.motorbikeOnHighway {
                return ("motorcycle", ["use_highways": options.avoidHighways ? 0.0 : 1.0, "use_tolls": options.avoidTolls ? 0.0 : 0.5])
            }
            return ("motor_scooter", ["top_speed": 60, "use_primary": 0.8])
        case .bicycle: return ("bicycle", ["bicycle_type": "Hybrid"])
        case .walk: return ("pedestrian", [:])
        }
    }

    static func routes(from: Coord, heading: Double?, stops: [Coord], destination: String, mode: TravelMode, options: RouteOptions,
                       alternates: Bool = true) async throws -> [RoutePlan] {
        let (costing, costingOptions) = costing(mode, options)
        var locations: [[String: Any]] = [["lat": from.lat, "lon": from.lon, "type": "break"]]
        if let heading { locations[0]["heading"] = Int(heading); locations[0]["heading_tolerance"] = 60 }
        for stop in stops { locations.append(["lat": stop.lat, "lon": stop.lon, "type": "break"]) }
        var body: [String: Any] = ["locations": locations, "costing": costing, "costing_options": [costing: costingOptions],
                                   "units": "kilometers", "language": "vi-VN"]
        if alternates, stops.count == 1 { body["alternates"] = 2 }
        let data = try await post("route", body)
        return try parseRoutes(data, mode: mode, destination: destination, stops: stops)
    }

    static func parseRoutes(_ data: Data, mode: TravelMode, destination: String, stops: [Coord]) throws -> [RoutePlan] {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        let trips = [reply.trip] + (reply.alternates ?? []).map(\.trip)
        let plans = trips.compactMap { plan($0, mode: mode, destination: destination, stops: stops) }
        guard !plans.isEmpty else { throw ServiceError.noRoute("Không tìm được đường giữa hai điểm này.") }
        return plans
    }

    private static func plan(_ trip: Trip, mode: TravelMode, destination: String, stops: [Coord]) -> RoutePlan? {
        var shape: [Coord] = []
        var indexed: [(Int, RawManeuver)] = []
        for (legIndex, leg) in trip.legs.enumerated() {
            let points = Geo.decodePolyline(leg.shape)
            // Điểm đầu của chặng sau trùng điểm cuối của chặng trước.
            let offset = shape.isEmpty ? 0 : shape.count - 1
            shape += shape.isEmpty ? points : Array(points.dropFirst())
            for m in leg.maneuvers {
                if legIndex > 0, (1...3).contains(m.type) { continue }
                indexed.append((offset + m.begin_shape_index, m))
            }
        }
        guard shape.count > 1 else { return nil }
        let line = Line(shape)
        let maneuvers = indexed.map { index, m in
            Maneuver(type: m.type, along: line.along[min(max(index, 0), shape.count - 1)], streets: m.street_names ?? [],
                     exitNumber: m.sign?.exit_number_elements?.first?.text,
                     signNames: (m.sign?.exit_branch_elements ?? m.sign?.exit_name_elements ?? []).map(\.text),
                     signToward: (m.sign?.exit_toward_elements ?? []).map(\.text), roundaboutExit: m.roundabout_exit_count)
        }
        return RoutePlan(mode: mode, destination: destination, shape: shape, maneuvers: maneuvers, duration: trip.summary.time, stops: stops,
                         hasToll: trip.summary.has_toll ?? false, hasHighway: trip.summary.has_highway ?? false)
    }

    /// Giới hạn tốc độ ghi trong OpenStreetMap dọc tuyến. Đoạn không có dữ liệu thì bỏ trống, không đoán.
    static func speeds(for plan: RoutePlan, options: RouteOptions) async throws -> [SpeedSpan] {
        let line = Line(plan.shape)
        let (costing, costingOptions) = costing(plan.mode, options)
        var spans: [SpeedSpan] = []
        var start = 0
        while start < plan.shape.count - 1 {
            var end = start + 1
            while end < plan.shape.count - 1, end - start < 6000, line.along[end] - line.along[start] < 60_000 { end += 1 }
            let body: [String: Any] = [
                "encoded_polyline": Geo.encodePolyline(Array(plan.shape[start...end])), "shape_match": "walk_or_snap",
                "costing": costing, "costing_options": [costing: costingOptions],
                "filters": ["attributes": ["edge.speed_limit", "edge.length"], "action": "include"],
            ]
            let data = try await post("trace_attributes", body)
            spans += parseSpeeds(data, from: line.along[start], to: line.along[end])
            start = end
        }
        return merge(spans)
    }

    static func parseSpeeds(_ data: Data, from: Double, to: Double) -> [SpeedSpan] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let edges = object["edges"] as? [[String: Any]] else { return [] }
        let lengths = edges.map { (($0["length"] as? NSNumber)?.doubleValue ?? 0) * 1000 }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return [] }
        // Chiều dài cạnh của máy chủ lệch nhẹ so với hình tuyến: co giãn cho khớp hai đầu.
        let scale = (to - from) / total
        guard (0.8...1.25).contains(scale) else { return [] }
        var at = from
        return zip(edges, lengths).compactMap { edge, length in
            let begin = at
            at += length * scale
            guard let limit = (edge["speed_limit"] as? NSNumber)?.intValue, (5...130).contains(limit) else { return nil }
            return SpeedSpan(from: begin, to: at, limit: limit)
        }
    }

    static func merge(_ spans: [SpeedSpan]) -> [SpeedSpan] {
        spans.reduce(into: []) { out, span in
            if let last = out.last, last.limit == span.limit, span.from - last.to < 1 { out[out.count - 1].to = span.to } else { out.append(span) }
        }
    }

    private static func post(_ path: String, _ body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await HTTP.send(request, gate: gate)
    }

    struct Reply: Decodable { let trip: Trip; let alternates: [Alternate]? }
    struct Alternate: Decodable { let trip: Trip }
    struct Trip: Decodable { let legs: [Leg]; let summary: Summary }
    struct Summary: Decodable { let time: Double; let length: Double; let has_toll: Bool?; let has_highway: Bool? }
    struct Leg: Decodable { let shape: String; let maneuvers: [RawManeuver] }
    struct RawManeuver: Decodable {
        let type: Int
        let street_names: [String]?
        let begin_shape_index: Int
        let roundabout_exit_count: Int?
        let sign: Sign?
    }
    struct Sign: Decodable {
        let exit_number_elements: [SignText]?
        let exit_branch_elements: [SignText]?
        let exit_toward_elements: [SignText]?
        let exit_name_elements: [SignText]?
    }
    struct SignText: Decodable { let text: String }
}

struct Road: Codable, Equatable {
    var major: Bool
    var points: [Coord]
}

/// Đường phố và biển báo quanh một khúc của tuyến.
struct RoadChunk: Codable { var roads: [Road]; var hazards: [Hazard] }

enum Overpass {
    static let chunkLength = 4000.0
    private static let servers = ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"]
    private static let gate = RateGate(gap: 2)

    static func chunkCount(_ length: Double) -> Int { max(1, Int((length / chunkLength).rounded(.up))) }

    static func query(_ points: [Coord]) -> String {
        let path = points.map { String(format: "%.5f,%.5f", $0.lat, $0.lon) }.joined(separator: ",")
        return """
        [out:json][timeout:25];
        way(around:220,\(path))[highway~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street)(_link)?$"];
        out tags geom qt;
        (
        node(around:18,\(path))[highway~"^(speed_camera|traffic_signals|stop|give_way)$"];
        node(around:18,\(path))[railway~"^(level_crossing|crossing)$"];
        node(around:18,\(path))[traffic_sign];
        node(around:18,\(path))[traffic_calming];
        node(around:18,\(path))[barrier=toll_booth];
        );
        out body qt;
        """
    }

    static func load(_ line: Line, chunk: Int) async throws -> RoadChunk {
        let from = Double(chunk) * chunkLength, to = min(line.length, from + chunkLength)
        let points = RouteMath.simplify(line.slice(from, to), tolerance: 8)
        var lastError: Error = ServiceError.busy
        for server in servers {
            do {
                var request = URLRequest(url: URL(string: server)!, timeoutInterval: 40)
                request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                let allowed = CharacterSet.alphanumerics
                request.httpBody = Data("data=\(query(points).addingPercentEncoding(withAllowedCharacters: allowed) ?? "")".utf8)
                return try parse(try await HTTP.send(request, gate: gate), line: line, from: from, to: to)
            } catch ServiceError.offline { throw ServiceError.offline } catch { lastError = error }
        }
        throw lastError
    }

    static func parse(_ data: Data, line: Line, from: Double, to: Double) throws -> RoadChunk {
        // Overpass quá tải vẫn có thể trả mã 200 kèm trang lỗi hoặc ghi chú lỗi: phải thử lại, không coi là "đường trống".
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.remark?.contains("error") != true else { throw ServiceError.busy }
        var chunk = RoadChunk(roads: [], hazards: [])
        var directed: [(Hazard, String?)] = []
        for e in reply.elements {
            if e.type == "way", let geometry = e.geometry, geometry.count > 1 {
                let kind = e.tags?["highway"] ?? ""
                let major = ["motorway", "trunk", "primary", "secondary", "tertiary"].contains { kind.hasPrefix($0) }
                chunk.roads.append(Road(major: major, points: geometry.map { Coord($0.lat, $0.lon) }))
            } else if e.type == "node", let lat = e.lat, let lon = e.lon,
                      var hazard = Hazard.from(id: e.id, coord: Coord(lat, lon), tags: e.tags ?? [:]),
                      let snap = line.snap(hazard.coord, from: from, to: to) {
                // Vạch dừng và biển của đường nhánh nằm cách tuyến vài mét: chỉ nhận điểm nằm ngay trên tuyến.
                let strict = [.stop, .yield, .ban, .speed, .info, .danger].contains(hazard.kind)
                guard snap.distance < (strict ? 6 : 20) else { continue }
                hazard.along = snap.along
                directed.append((hazard, e.tags?["traffic_sign:direction"] ?? e.tags?["traffic_signals:direction"] ?? e.tags?["direction"]))
            }
        }
        chunk.hazards = directed.filter { faces($0.0, $0.1, line: line, roads: chunk.roads) }.map(\.0)
        chunk.hazards = thin(chunk.hazards.sorted { $0.along < $1.along })
        return chunk
    }

    /// Biển ghi hướng forward/backward theo chiều vẽ của con đường chứa nó: bỏ biển dành cho chiều ngược lại.
    static func faces(_ h: Hazard, _ direction: String?, line: Line, roads: [Road]) -> Bool {
        guard let direction, direction == "forward" || direction == "backward" else { return true }
        for road in roads {
            guard let i = road.points.firstIndex(where: { Geo.distance($0, h.coord) < 0.5 }) else { continue }
            let a = max(0, i - 1), b = min(road.points.count - 1, i + 1)
            let same = abs(Geo.turn(Geo.bearing(road.points[a], road.points[b]), line.bearing(at: h.along))) < 90
            return same == (direction == "forward")
        }
        return true
    }

    /// Một ngã tư thường có nhiều nút đèn, biển: gộp loại giống nhau cách dưới 60 m.
    static func thin(_ hazards: [Hazard]) -> [Hazard] {
        var last: [String: Double] = [:]
        return hazards.filter { h in
            defer { last[h.title] = h.along }
            guard let before = last[h.title] else { return true }
            return h.along - before > 60
        }
    }

    private struct Reply: Decodable { let elements: [Element]; let remark: String? }
    private struct Element: Decodable {
        let type: String
        let id: Int
        let lat: Double?
        let lon: Double?
        let tags: [String: String]?
        let geometry: [GeoPoint]?
    }
    private struct GeoPoint: Decodable { let lat: Double; let lon: Double }
}
