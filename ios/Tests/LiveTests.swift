import XCTest
@testable import BandNav

/// Gọi máy chủ thật: chứng minh app đọc đúng trả lời hiện tại, ở Việt Nam và Nhật.
final class LiveTests: XCTestCase {
    private func check(_ name: String, from: Coord, to: Coord, mode: TravelMode) async throws {
        let plan: RoutePlan
        do {
            plan = try await Valhalla.routes(from: from, heading: nil, stops: [to], destination: name, mode: mode, options: .init())[0]
        } catch ServiceError.busy { throw XCTSkip("máy chủ bận") }
        let line = Line(plan.shape)
        XCTAssertGreaterThan(plan.maneuvers.count, 2)
        XCTAssertEqual(plan.maneuvers.last?.isArrival, true)
        XCTAssertEqual(plan.maneuvers.last!.along, line.length, accuracy: 30)
        let speeds = (try? await Valhalla.speeds(for: plan, options: .init())) ?? []
        var chunk = RoadChunk(roads: [], hazards: [])
        for attempt in 0..<3 where chunk.roads.isEmpty {
            do { chunk = try await Overpass.load(line, chunk: 0) } catch { print("LIVE \(name): Overpass lần \(attempt + 1): \(error)") }
        }
        print("LIVE \(name): \(Int(line.length)) m, \(Int(plan.duration)) s, \(plan.maneuvers.count) chỗ rẽ, tốc độ \(speeds.map { "\($0.limit)@\(Int($0.from))-\(Int($0.to))" }), \(chunk.roads.count) đường, biển: \(chunk.hazards.map { "\($0.title)@\(Int($0.along))" })")
        for m in plan.maneuvers { print("LIVE   \(Int(m.along)) \(m.type) \(m.icon) \(m.spoken)") }
        var frames: [[String: Any]] = []
        var guidance = Guidance(plan: plan, length: line.length)
        guidance.setSpeeds(speeds)
        for fraction in [0.05, 0.3, 0.6] {
            let d = min(3800, line.length * fraction), speed = 10.0
            let out = guidance.update(along: d, fix: Fix(coord: line.coord(at: d), speed: speed), hazards: chunk.hazards, settings: .init())
            let ahead = BandMap.metersAhead(speed: speed, toTurn: out.toNext)
            var nav = BandNavMessage(icon: out.next?.icon ?? "up", distance: Format.distance(out.toNext), road: out.next?.road ?? "", eta: "Den 10:42",
                                     remaining: Format.distance(out.remaining), speed: 36, limit: out.limit)
            if let h = out.hazard, h.showsOnBand(toTurn: out.toNext) { nav.alert = (h.bandIcon, h.bandTitle, Format.distance(out.toHazard)) }
            let map = BandMap.segments(at: line.coord(at: d), heading: line.bearing(at: d), metersAhead: ahead, route: line.slice(d - ahead * 0.35, d + ahead * 1.6), roads: chunk.roads)
            frames.append(["n": try JSONSerialization.jsonObject(with: nav.encoded()), "m": map])
        }
        let json = try JSONSerialization.data(withJSONObject: frames)
        print("BANDFRAMES \(name) \(String(decoding: json, as: UTF8.self))")
    }

    func testVietnam() async throws { try await check("SaiGon", from: Coord(10.77257, 106.69801), to: Coord(10.80175, 106.71142), mode: .motorbike) }
    func testJapan() async throws { try await check("Amagasaki", from: Coord(34.7336, 135.4067), to: Coord(34.7370, 135.3416), mode: .car) }
}
