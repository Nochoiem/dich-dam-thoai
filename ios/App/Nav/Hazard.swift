import Foundation

struct Hazard: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case camera, rail, stop, yield, bump, toll, light, ban, danger, speed, info }
    var id: Int
    var kind: Kind
    var coord: Coord
    var title: String
    var along: Double = 0

    var bandIcon: String {
        switch kind {
        case .camera: "cam"
        case .rail: "rail"
        case .stop, .yield: "stop"
        case .bump: "bump"
        case .toll: "toll"
        case .light: "light"
        case .ban: "no"
        default: "warn"
        }
    }

    /// Dòng cảnh báo trên vòng chỉ chứa khoảng 12 chữ.
    var bandTitle: String {
        switch kind {
        case .camera: title.replacingOccurrences(of: "Camera tốc độ", with: "Camera")
        case .rail: "Đường sắt"
        case .light: "Đèn"
        case .danger: "Nguy hiểm"
        case .ban: title == "Cấm đi ngược chiều" ? "Cấm ngược" : title
        case .stop: "Dừng lại"
        case .speed: title.replacingOccurrences(of: "Giới hạn ", with: "Tối đa ").replacingOccurrences(of: " km/h", with: "")
        case .info: "Biển cấm"
        case .yield, .bump, .toll: title
        }
    }

    /// Sắp tới chỗ rẽ thì vòng ưu tiên tên đường hơn đèn và biển thường.
    func showsOnBand(toTurn: Double?) -> Bool { isSpoken || (toTurn ?? .infinity) > 200 }

    var symbol: String {
        switch kind {
        case .camera: "camera.fill"
        case .rail: "tram.fill"
        case .stop, .yield: "hand.raised.fill"
        case .bump: "water.waves"
        case .toll: "banknote.fill"
        case .light: "light.beacon.max.fill"
        case .ban: "nosign"
        case .speed: "gauge.with.needle"
        case .info: "signpost.right.fill"
        case .danger: "exclamationmark.triangle.fill"
        }
    }

    /// Nhỏ hơn là quan trọng hơn. Đèn giao thông và biển thường chỉ hiện, không đọc.
    var priority: Int {
        switch kind { case .camera: 0; case .rail: 1; case .ban: 2; case .stop: 3; case .danger: 4; case .bump: 5; case .toll: 6; case .yield: 7; case .speed: 8; case .light: 9; case .info: 10 }
    }
    var isSpoken: Bool { priority <= 6 }

    /// "Cấm ô tô" không liên quan tới xe máy, và ngược lại.
    func applies(to mode: TravelMode) -> Bool {
        switch title {
        case "Cấm ô tô": mode == .car
        case "Cấm mô tô": mode == .motorbike
        case "Cấm xe tải": false
        default: mode.isMotor || kind == .rail || kind == .danger || mode == .bicycle && kind != .camera && kind != .toll
        }
    }

    /// Đọc một điểm OpenStreetMap. Trả nil nếu không phải thứ cần báo.
    static func from(id: Int, coord: Coord, tags: [String: String]) -> Hazard? {
        func make(_ kind: Kind, _ title: String) -> Hazard { Hazard(id: id, kind: kind, coord: coord, title: title) }
        if tags["highway"] == "speed_camera" {
            return make(.camera, tags["maxspeed"].map { "Camera tốc độ \($0)" } ?? "Camera tốc độ")
        }
        if let railway = tags["railway"], railway == "level_crossing" || railway == "crossing" { return make(.rail, "Đường sắt cắt ngang") }
        if tags["barrier"] == "toll_booth" { return make(.toll, "Trạm thu phí") }
        if let sign = tags["traffic_sign"], let found = TrafficSign.describe(sign) { return make(found.kind, found.title) }
        if let calming = tags["traffic_calming"], calming != "island", calming != "no" { return make(.bump, "Gờ giảm tốc") }
        switch tags["highway"] {
        case "stop": return make(.stop, "Biển dừng lại")
        case "give_way": return make(.yield, "Nhường đường")
        case "traffic_signals": return make(.light, "Đèn giao thông")
        default: return nil
        }
    }
}

/// Mã biển trong OpenStreetMap: Việt Nam theo QCVN 41, Nhật theo số biển, và tên chung.
enum TrafficSign {
    static func describe(_ raw: String) -> (kind: Hazard.Kind, title: String)? {
        for part in raw.split(whereSeparator: { ";,".contains($0) }) {
            if let found = one(part.trimmingCharacters(in: .whitespaces)) { return found }
        }
        return nil
    }

    private static func one(_ sign: String) -> (Hazard.Kind, String)? {
        let upper = sign.uppercased()
        if upper == "STOP" { return (.stop, "Biển dừng lại") }
        if upper == "GIVE_WAY" { return (.yield, "Nhường đường") }
        if upper == "HAZARD" { return (.danger, "Biển nguy hiểm") }
        if upper == "OVERTAKING" { return (.ban, "Cấm vượt") }
        let pieces = upper.split(separator: ":", maxSplits: 1).map(String.init)
        guard pieces.count == 2 else { return nil }
        // "P.127*50", "P.127[50]", "323[50]"
        let code = String(pieces[1].prefix { !"*[(".contains($0) }).trimmingCharacters(in: .whitespaces)
        let value = pieces[1].dropFirst(code.count).filter(\.isNumber)
        switch pieces[0] {
        case "VN": return vietnam(code.replacingOccurrences(of: " ", with: ""), String(value))
        case "JP": return japan(code, String(value))
        default: return nil
        }
    }

    private static func vietnam(_ raw: String, _ value: String) -> (Hazard.Kind, String)? {
        // Chuẩn hoá "P127", "P-127", "P.127" về "P.127".
        var code = raw.replacingOccurrences(of: "-", with: ".")
        if let first = code.first, first.isLetter, code.dropFirst().first?.isNumber == true { code = "\(first).\(code.dropFirst())" }
        let exact: [String: (Hazard.Kind, String)] = [
            "P.101": (.ban, "Đường cấm"), "P.102": (.ban, "Cấm đi ngược chiều"), "P.103A": (.ban, "Cấm ô tô"),
            "P.104": (.ban, "Cấm mô tô"), "P.106A": (.ban, "Cấm xe tải"), "P.123A": (.ban, "Cấm rẽ trái"),
            "P.123B": (.ban, "Cấm rẽ phải"), "P.124A": (.ban, "Cấm quay đầu"), "P.125": (.ban, "Cấm vượt"),
            "R.122": (.stop, "Biển dừng lại"), "W.201A": (.danger, "Ngoặt trái nguy hiểm"), "W.201B": (.danger, "Ngoặt phải nguy hiểm"),
            "W.208": (.yield, "Giao với đường ưu tiên"), "W.210": (.rail, "Đường sắt có rào chắn"), "W.211A": (.rail, "Đường sắt không rào chắn"),
            "W.219": (.danger, "Dốc xuống nguy hiểm"), "W.220": (.danger, "Dốc lên nguy hiểm"), "W.224": (.danger, "Người đi bộ cắt ngang"),
            "W.225": (.danger, "Khu vực trẻ em"), "W.227": (.danger, "Công trường"),
        ]
        if code == "P.127" { return (.speed, value.isEmpty ? "Biển giới hạn tốc độ" : "Giới hạn \(value) km/h") }
        if let found = exact[code] { return found }
        if code.hasPrefix("W.") { return (.danger, "Biển cảnh báo nguy hiểm") }
        if code.hasPrefix("P.") { return (.info, "Biển cấm \(code)") }
        return nil
    }

    private static func japan(_ code: String, _ value: String) -> (Hazard.Kind, String)? {
        switch code {
        case "303": return (.ban, "Cấm đi ngược chiều")
        case "323": return (.speed, value.isEmpty ? "Biển giới hạn tốc độ" : "Giới hạn \(value) km/h")
        case "329", "329-A": return (.yield, "Đi chậm")
        case "330", "330-A": return (.stop, "Biển dừng lại")
        default: return nil
        }
    }
}
