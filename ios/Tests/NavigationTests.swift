import XCTest
@testable import BandNav

final class NavigationTests: XCTestCase {
    private let origin = Coord(10.77, 106.69)
    /// Điểm cách gốc x mét về đông, y mét về bắc.
    private func at(_ x: Double, _ y: Double) -> Coord {
        Coord(origin.lat + y / Geo.metersPerDegree, origin.lon + x / (Geo.metersPerDegree * cos(origin.lat * .pi / 180)))
    }

    /// Đi bắc 1000 m, rẽ phải, đi đông 500 m.
    private func plan(speeds: [SpeedSpan] = []) -> RoutePlan {
        RoutePlan(mode: .motorbike, destination: "Nhà", shape: [at(0, 0), at(0, 500), at(0, 1000), at(500, 1000)],
                  maneuvers: [Maneuver(type: 1, along: 0), Maneuver(type: 10, along: 1000, streets: ["Đường Lê Lợi"]), Maneuver(type: 4, along: 1500)],
                  duration: 150, stops: [at(500, 1000)], speeds: speeds)
    }

    private func drive(_ plan: RoutePlan, speed: Double, hazards: [Hazard] = [], settings: Guidance.Settings = .init()) -> [(Double, Guidance.Output)] {
        let line = Line(plan.shape)
        var tracker = RouteTracker(line), guidance = Guidance(plan: plan, length: line.length)
        var out: [(Double, Guidance.Output)] = []
        let start = Date()
        for second in 0...Int(line.length / speed) + 1 {
            let d = min(line.length, Double(second) * speed)
            let fix = Fix(coord: line.coord(at: d), speed: speed, course: line.bearing(at: d), time: start.addingTimeInterval(Double(second)))
            XCTAssertFalse(tracker.update(fix), "lạc ở \(d)")
            XCTAssertEqual(tracker.along, d, accuracy: 3)
            out.append((d, guidance.update(along: tracker.along, fix: fix, hazards: hazards, settings: settings)))
        }
        return out
    }

    func testPolylineRoundTrip() {
        let points = [Coord(10.123456, 106.654321), Coord(-33.5, -70.25), Coord(34.7336, 135.4067)]
        for (a, b) in zip(Geo.decodePolyline(Geo.encodePolyline(points)), points) {
            XCTAssertEqual(a.lat, b.lat, accuracy: 1e-6)
            XCTAssertEqual(a.lon, b.lon, accuracy: 1e-6)
        }
        // Mẫu trong tài liệu của Google, độ chính xác 5 số.
        let google = Geo.decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 1e5)
        XCTAssertEqual(google.map(\.lat), [38.5, 40.7, 43.252])
    }

    func testGuidanceSpeaksEachStageOnceThenArrives() {
        let steps = drive(plan(), speed: 11)
        let speech = steps.flatMap { $0.1.speech.map(\.text) }
        XCTAssertEqual(speech.filter { $0.contains("rẽ phải vào Đường Lê Lợi") }.count, 3, "\(speech)")
        XCTAssertEqual(speech.filter { $0.hasPrefix("Đã đến nơi") }.count, 1, "\(speech)")
        XCTAssertTrue(steps.last!.1.arrived)
        let now = steps.first { $0.1.speech.contains { $0.text.hasPrefix("rẽ phải") } }!
        XCTAssertTrue((920..<1000).contains(now.0), "\(now.0)")
        XCTAssertEqual(now.1.buzz, 2)
    }

    func testOverspeedNeedsTwoSecondsAndRespectsTolerance() {
        let p = plan(speeds: [SpeedSpan(from: 0, to: 1500, limit: 40)])
        XCTAssertFalse(drive(p, speed: 44 / 3.6).contains { $0.1.over })
        let fast = drive(p, speed: 60 / 3.6)
        XCTAssertFalse(fast[1].1.over)
        XCTAssertTrue(fast[3].1.over)
        XCTAssertEqual(fast.flatMap(\.1.speech).filter { $0.text.contains("quá tốc độ") }.count, 3)
        XCTAssertFalse(drive(plan(), speed: 30).contains { $0.1.over }, "không có dữ liệu thì không báo")
    }

    func testHazardWarnsOnceAndIgnoresOtherVehicles() {
        func hazard(_ id: Int, _ kind: Hazard.Kind, _ title: String) -> Hazard { Hazard(id: id, kind: kind, coord: at(0, 600), title: title, along: 600) }
        let steps = drive(plan(), speed: 11, hazards: [hazard(1, .camera, "Camera tốc độ"), hazard(2, .ban, "Cấm ô tô")])
        let speech = steps.flatMap { $0.1.speech.map(\.text) }
        XCTAssertEqual(speech.filter { $0.contains("camera") }.count, 1)
        XCTAssertFalse(speech.contains { $0.contains("ô tô") })
        XCTAssertNil(steps.last { $0.0 > 620 }!.1.hazard)
    }

    func testTrackerAsksForRerouteOnlyAfterStayingOff() {
        var tracker = RouteTracker(Line(plan().shape))
        let t = Date()
        XCTAssertFalse(tracker.update(Fix(coord: at(0, 100), speed: 10, time: t)))
        XCTAssertFalse(tracker.update(Fix(coord: at(90, 120), speed: 10, time: t.addingTimeInterval(1))))
        XCTAssertFalse(tracker.update(Fix(coord: at(95, 130), speed: 10, time: t.addingTimeInterval(3))))
        XCTAssertTrue(tracker.update(Fix(coord: at(100, 150), speed: 10, time: t.addingTimeInterval(6))))
    }

    func testTrackerDoesNotJumpWhereRouteCrossesItself() {
        // Vòng lại và cắt qua chính nó ở (0, 300).
        let line = Line([at(0, 0), at(0, 600), at(300, 600), at(300, 300), at(-300, 300)])
        var tracker = RouteTracker(line)
        for y in stride(from: 0.0, through: 320, by: 10) { _ = tracker.update(Fix(coord: at(0, y), speed: 10)) }
        XCTAssertEqual(tracker.along, 320, accuracy: 5)
    }

    func testBandMapHeadingUp() {
        let route = [at(0, 0), at(0, 100), at(80, 100)]
        let north = BandMap.segments(at: at(0, 0), heading: 0, metersAhead: 176, route: route, roads: [])
        XCTAssertEqual(north.count, 10)
        XCTAssertEqual(Array(north[0..<5]), [168, 126, 100, -90, 2])
        XCTAssertEqual(Array(north[5..<10]), [208, 76, 80, 0, 2])
        // Quay mặt sang đông: đoạn đi bắc nằm bên trái.
        let east = BandMap.segments(at: at(0, 0), heading: 90, metersAhead: 176, route: [at(0, 0), at(0, 100)], roads: [])
        XCTAssertLessThan(east[0], 168)
        XCTAssertEqual(abs(east[3]), 0)
    }

    func testBandMapStaysInsideAndWithinLimit() {
        let roads = (0..<200).map { i in Road(major: i % 5 == 0, points: [at(Double(i * 7 % 600) - 300, -400), at(Double(i * 13 % 600) - 300, 600)]) }
        let data = BandMap.segments(at: at(0, 0), heading: 33, metersAhead: 200, route: [at(0, -500), at(0, 900)], roads: roads)
        XCTAssertLessThanOrEqual(data.count / 5, BandMap.maxSegments)
        XCTAssertEqual(data.suffix(1), [2])
        for i in stride(from: 0, to: data.count, by: 5) {
            let half = Double(data[i + 2]) / 2, a = Double(data[i + 3]) * .pi / 180
            for s in [-1.0, 1.0] {
                XCTAssertTrue((6...330).contains(Double(data[i]) + s * half * cos(a)))
                XCTAssertTrue((6...230).contains(Double(data[i + 1]) + s * half * sin(a)))
            }
        }
        let size = try! JSONSerialization.data(withJSONObject: ["t": "m", "p": data] as [String: Any]).count
        XCTAssertLessThan(size, 1200)
    }

    func testTrafficSigns() {
        XCTAssertEqual(TrafficSign.describe("VN:P.127*50")?.title, "Giới hạn 50 km/h")
        XCTAssertEqual(TrafficSign.describe("VN:P127[60]")?.title, "Giới hạn 60 km/h")
        XCTAssertEqual(TrafficSign.describe("VN:P.123a")?.title, "Cấm rẽ trái")
        XCTAssertEqual(TrafficSign.describe("VN:W.999")?.kind, .danger)
        XCTAssertEqual(TrafficSign.describe("JP:330-A")?.title, "Biển dừng lại")
        XCTAssertEqual(TrafficSign.describe("JP:323[40]")?.title, "Giới hạn 40 km/h")
        XCTAssertNil(TrafficSign.describe("city_limit"))
    }

    func testMapLinks() {
        XCTAssertEqual(MapLink.coordinates(in: "https://www.google.com/maps/place/X/@10.1,106.2,17z/data=!3d10.7769!4d106.7009"), Coord(10.7769, 106.7009))
        XCTAssertEqual(MapLink.coordinates(in: "https://maps.google.com/?q=34.7336,135.4067"), Coord(34.7336, 135.4067))
        XCTAssertEqual(MapLink.coordinates(in: " 10.7769, 106.7009 "), Coord(10.7769, 106.7009))
        XCTAssertNil(MapLink.coordinates(in: "123 Lê Lợi"))
    }

    func testSpokenDistances() {
        XCTAssertEqual(Format.spoken(1500), "1 phẩy 5 ki lô mét")
        XCTAssertEqual(Format.spoken(310), "300 mét")
        XCTAssertEqual(Format.distance(1234), "1,2 km")
    }
}
