import Combine
import CoreLocation
import Foundation

@MainActor
final class LocationSource: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var last: Fix?
    @Published private(set) var status: CLAuthorizationStatus
    var onFix: ((Fix) -> Void)?

    private let manager = CLLocationManager()
    private var simulation: Timer?

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func ask() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    /// Đang dẫn đường thì chạy tiếp khi khoá màn hình.
    func navigating(_ on: Bool) {
        manager.desiredAccuracy = on ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyBest
        manager.activityType = on ? .automotiveNavigation : .other
        manager.pausesLocationUpdatesAutomatically = !on
        manager.allowsBackgroundLocationUpdates = on
        manager.showsBackgroundLocationIndicator = on
        if on { manager.startUpdatingLocation() } else { stopSimulation() }
    }

    func simulate(_ line: Line, speed: Double, startAt: Double = 0) {
        stopSimulation()
        var along = startAt
        manager.stopUpdatingLocation()
        simulation = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                along = min(line.length, along + speed * 0.5)
                self?.publish(Fix(coord: line.coord(at: along), speed: along < line.length ? speed : 0, course: line.bearing(at: along)))
                if along >= line.length { timer.invalidate() }
            }
        }
    }

    var isSimulating: Bool { simulation != nil }

    func stopSimulation() {
        guard simulation != nil else { return }
        simulation?.invalidate()
        simulation = nil
        manager.startUpdatingLocation()
    }

    private func publish(_ fix: Fix) {
        last = fix
        onFix?(fix)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.status = status
            if status == .authorizedWhenInUse || status == .authorizedAlways { self.manager.startUpdatingLocation() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 200 else { return }
        let fix = Fix(coord: Coord(l.coordinate), speed: max(0, l.speed), course: l.course >= 0 && l.speed > 1 ? l.course : nil,
                      accuracy: l.horizontalAccuracy, time: l.timestamp)
        Task { @MainActor in if self.simulation == nil { self.publish(fix) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
