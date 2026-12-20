import Foundation

struct Place: Codable, Equatable, Identifiable, Hashable {
    var name: String
    var detail: String
    var lat: Double
    var lon: Double
    var id: String { "\(lat),\(lon),\(name)" }
    var coord: Coord { Coord(lat, lon) }
}

struct SavedTrip: Codable, Identifiable {
    var id: String
    var name: String
    var date: Date
    var plan: RoutePlan
    var chunks: [Int: RoadChunk]
    var isComplete: Bool { chunks.count >= Overpass.chunkCount(Line(plan.shape).length) }
}

enum BandMode: String, Codable, CaseIterable, Identifiable {
    case app, notify, off
    var id: String { rawValue }
    var title: String { switch self { case .app: "App trên vòng"; case .notify: "Thông báo"; case .off: "Tắt" } }
}

struct AppSettings: Codable, Equatable {
    var mode = TravelMode.motorbike
    var options = RouteOptions()
    var guidance = Guidance.Settings()
    var voice = true
    var bandMode = BandMode.app
    var bandMap = true
    var mapInterval = 1.0
}

/// Tệp JSON trong thư mục riêng của app.
enum Store {
    private static let folder: URL = {
        let url = URL.applicationSupportDirectory.appendingPathComponent("BandNav")
        try? FileManager.default.createDirectory(at: url.appendingPathComponent("trips"), withIntermediateDirectories: true)
        return url
    }()

    static func load<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: folder.appendingPathComponent(name), options: .atomic) }
    }

    static func trips() -> [SavedTrip] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("trips").path)) ?? []
        return files.compactMap { load("trips/\($0)", SavedTrip.self) }.sorted { $0.date > $1.date }
    }

    static func save(_ trip: SavedTrip) { save(trip, "trips/\(trip.id).json") }
    static func delete(_ trip: SavedTrip) { try? FileManager.default.removeItem(at: folder.appendingPathComponent("trips/\(trip.id).json")) }
}
