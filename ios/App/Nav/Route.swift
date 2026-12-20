import Foundation

enum TravelMode: String, Codable, CaseIterable, Identifiable {
    case motorbike, car, bicycle, walk
    var id: String { rawValue }
    var title: String {
        switch self { case .motorbike: "Xe máy"; case .car: "Ô tô"; case .bicycle: "Xe đạp"; case .walk: "Đi bộ" }
    }
    var symbol: String {
        switch self { case .motorbike: "motorcycle"; case .car: "car.fill"; case .bicycle: "bicycle"; case .walk: "figure.walk" }
    }
    var isMotor: Bool { self == .motorbike || self == .car }
}

struct Maneuver: Codable, Equatable {
    var type: Int
    /// Quãng đường từ đầu tuyến tới chỗ rẽ.
    var along: Double
    var streets: [String] = []
    /// Biển chỉ dẫn ở chỗ rẽ.
    var exitNumber: String?
    var signNames: [String] = []
    var signToward: [String] = []
    var roundaboutExit: Int?

    var isArrival: Bool { (4...6).contains(type) }
    var isStart: Bool { (1...3).contains(type) }
    /// "Đi tiếp" hay "đổi tên đường" không phải chỗ cần rẽ.
    var isPassive: Bool { type == 7 || type == 8 || isStart || type == 0 }

    var icon: String {
        switch type {
        case 4, 5, 6: "fin"
        case 9, 18, 20, 23: "sr"
        case 10: "r"
        case 11: "xr"
        case 12: "ur"
        case 13: "ul"
        case 14: "xl"
        case 15: "l"
        case 16, 19, 21, 24: "sl"
        case 25, 38: "mr"
        case 37: "ml"
        case 26, 27: "rb"
        default: "up"
        }
    }

    var symbol: String {
        switch icon {
        case "fin": "flag.checkered"
        case "sr": "arrow.up.right"
        case "r": "arrow.turn.up.right"
        case "xr": "arrow.turn.right.down"
        case "ur": "arrow.uturn.down"
        case "ul": "arrow.uturn.left"
        case "xl": "arrow.turn.left.down"
        case "l": "arrow.turn.up.left"
        case "sl": "arrow.up.left"
        case "mr", "ml": "arrow.triangle.merge"
        case "rb": "arrow.triangle.2.circlepath"
        default: "arrow.up"
        }
    }

    var action: String {
        switch type {
        case 4: "đến nơi"
        case 5: "đến nơi, bên phải đường"
        case 6: "đến nơi, bên trái đường"
        case 9: "chếch phải"
        case 10: "rẽ phải"
        case 11: "rẽ gắt sang phải"
        case 12, 13: "quay đầu"
        case 14: "rẽ gắt sang trái"
        case 15: "rẽ trái"
        case 16: "chếch trái"
        case 17: "đi thẳng vào nhánh dẫn"
        case 18: "vào nhánh dẫn bên phải"
        case 19: "vào nhánh dẫn bên trái"
        case 20: "ra ở lối bên phải"
        case 21: "ra ở lối bên trái"
        case 22: "giữ làn đi thẳng"
        case 23: "giữ bên phải"
        case 24: "giữ bên trái"
        case 25, 37, 38: "nhập làn"
        case 26: roundaboutExit.map { "vào vòng xuyến, ra lối thứ \($0)" } ?? "vào vòng xuyến"
        case 27: "ra khỏi vòng xuyến"
        case 28: "lên phà"
        case 29: "xuống phà"
        default: "đi thẳng"
        }
    }

    /// Chữ trên biển chỉ dẫn, ví dụ "Lối ra 12 · Hà Nội".
    var signText: String? {
        var parts: [String] = []
        if let exitNumber { parts.append("Lối ra \(exitNumber)") }
        parts += signNames.prefix(1)
        if !signToward.isEmpty { parts.append("hướng " + signToward.prefix(2).joined(separator: ", ")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var road: String { signText ?? streets.first ?? "" }

    var spoken: String {
        if let signText { return "\(action), \(signText.replacingOccurrences(of: " · ", with: ", "))" }
        if let street = streets.first, !isArrival { return "\(action) vào \(street)" }
        return action
    }
}

struct SpeedSpan: Codable, Equatable { var from: Double; var to: Double; var limit: Int }

struct RoutePlan: Codable {
    var mode: TravelMode
    var destination: String
    var shape: [Coord]
    var maneuvers: [Maneuver]
    var duration: Double
    /// Điểm dừng giữa đường và điểm cuối.
    var stops: [Coord]
    var speeds: [SpeedSpan] = []
    var hasToll = false
    var hasHighway = false

    func limit(at along: Double) -> Int? {
        speeds.first { $0.from <= along && along < $0.to }?.limit
    }
}
