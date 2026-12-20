import Foundation

/// Chạy thử không cần đi đường: `-demo` dẫn một chuyến mô phỏng với dữ liệu thật từ mạng (dùng cho CI chụp màn hình).
@MainActor
enum Demo {
    static func run(_ model: AppModel) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-demo") else { return false }
        let from = Coord(10.77257, 106.69801), to = Place(name: "Nhà thờ Đức Bà", detail: "Quận 1", lat: 10.77978, lon: 106.69900)
        model.session.settings.bandMode = .off
        model.session.settings.mode = .motorbike
        Task {
            do {
                let plans = try await Valhalla.routes(from: from, heading: nil, stops: [to.coord], destination: to.name, mode: .motorbike, options: .init())
                guard let plan = plans.first else { return }
                model.session.start(plan, simulateSpeed: 8)
            } catch { print("DEMO-ERROR \(error)") }
        }
        return true
    }
}
