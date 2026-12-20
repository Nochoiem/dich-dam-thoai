import Combine
import Foundation
import UserNotifications

/// Điều phối: tìm đường, bám đường, tải đường phố và biển báo, nói, gửi lên vòng.
@MainActor
final class NavSession: ObservableObject {
    enum Phase { case idle, loading, choosing, navigating, arrived }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var plans: [RoutePlan] = []
    @Published var selected = 0
    @Published private(set) var output = Guidance.Output()
    @Published private(set) var fix: Fix?
    @Published private(set) var heading = 0.0
    @Published private(set) var hazards: [Hazard] = []
    @Published private(set) var message: String?
    @Published private(set) var rerouting = false
    @Published private(set) var offlineProgress: Double?
    @Published var settings: AppSettings { didSet { if settings != oldValue { settingsChanged() } } }
    @Published private(set) var destination: Place?
    @Published private(set) var offRoute = false
    @Published private(set) var gpsLost = false

    let location: LocationSource
    let bandApp: BandApp
    let voice = Voice()

    private(set) var plan: RoutePlan?
    private(set) var line = Line([])
    private var tracker: RouteTracker?
    private var guidance: Guidance?
    private var chunks: [Int: RoadChunk] = [:]
    private var chunkRetry: [Int: Date] = [:]
    private var loader: Task<Void, Never>?
    private var planner: Task<Void, Never>?
    private var tripID = UUID().uuidString
    private var lastReroute = Date.distantPast
    private var passedStops = 0
    private var lastNotification = ""
    private var watchdog: Timer?
    private var lastFixAt = Date()
    /// Bỏ kết quả mạng của chuyến đã kết thúc.
    private var generation = 0

    init(location: LocationSource, bandApp: BandApp) {
        self.location = location
        self.bandApp = bandApp
        settings = Store.load("settings.json", AppSettings.self) ?? AppSettings()
        location.onFix = { [weak self] in self?.ingest($0) }
        settingsChanged()
    }

    private func settingsChanged() {
        voice.enabled = settings.voice
        bandApp.mapInterval = settings.mapInterval
        Store.save(settings, "settings.json")
    }

    // MARK: chọn tuyến

    func findRoutes(to place: Place, via: [Place] = []) {
        guard let from = location.last?.coord else { message = "Chưa có vị trí. Cho phép định vị rồi thử lại."; return }
        destination = place
        phase = .loading
        message = nil
        planner?.cancel()
        planner = Task {
            do {
                let found = try await Valhalla.routes(from: from, heading: nil, stops: via.map(\.coord) + [place.coord], destination: place.name,
                                                      mode: settings.mode, options: settings.options)
                guard !Task.isCancelled else { return }
                plans = found
                selected = 0
                phase = .choosing
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
                phase = .idle
            }
        }
    }

    func cancelChoice() {
        planner?.cancel()
        plans = []
        destination = nil
        message = nil
        phase = .idle
    }

    // MARK: dẫn đường

    func start(_ plan: RoutePlan, saved: SavedTrip? = nil, simulateSpeed: Double? = nil, simulateFrom: Double = 0) {
        tripID = saved?.id ?? UUID().uuidString
        chunks = saved?.chunks ?? [:]
        passedStops = 0
        use(plan)
        plans = []
        phase = .navigating
        message = nil
        location.navigating(true)
        watch()
        if settings.bandMode == .app { bandApp.begin() }
        if settings.bandMode == .notify { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        voice.say([Speech(text: "Bắt đầu dẫn đường, \(Format.spoken(line.length)), khoảng \(Format.duration(plan.duration))")])
        if let simulateSpeed { location.simulate(line, speed: simulateSpeed, startAt: simulateFrom) } else if let last = location.last { ingest(last) }
    }

    private func use(_ plan: RoutePlan) {
        generation += 1
        loader?.cancel()
        loader = nil
        chunkRetry = [:]
        self.plan = plan
        line = Line(plan.shape)
        tracker = RouteTracker(line)
        guidance = Guidance(plan: plan, length: line.length)
        refreshHazards()
        if plan.mode.isMotor, plan.speeds.isEmpty { loadSpeeds(plan) }
    }

    func stop(_ reason: String = "Đã dừng dẫn đường") {
        generation += 1
        planner?.cancel()
        loader?.cancel()
        loader = nil
        location.navigating(false)
        bandApp.end(reason)
        voice.stop()
        unwatch()
        plan = nil
        tracker = nil
        guidance = nil
        chunks = [:]
        hazards = []
        output = .init()
        rerouting = false
        message = nil
        destination = nil
        phase = .idle
    }

    private func ingest(_ fix: Fix) {
        self.fix = fix
        lastFixAt = Date()
        if gpsLost { gpsLost = false }
        guard phase == .navigating, var tracker, var guidance, let plan else {
            if let course = fix.course { heading = course }
            return
        }
        let lost = tracker.update(fix)
        self.tracker = tracker
        let off = !tracker.started || lost || tracker.offset > 60
        if off != offRoute { offRoute = off }
        let out = guidance.update(along: tracker.along, fix: fix, hazards: hazards, settings: settings.guidance, muted: off)
        self.guidance = guidance
        let onRoute = tracker.started && tracker.offset < 35
        heading = onRoute ? line.bearing(at: tracker.along) : (fix.course ?? heading)
        output = out
        voice.say(out.speech)
        if plan.stops.count > 1 {
            passedStops = plan.maneuvers.filter { $0.isArrival && $0.along <= tracker.along + 25 }.count
        }
        if out.arrived { finish(out); return }
        sendBand(out, fix: fix, along: tracker.along)
        if lost { reroute(fix) }
        loadChunks(along: tracker.along)
    }

    private func finish(_ out: Guidance.Output) {
        generation += 1
        phase = .arrived
        loader?.cancel()
        location.navigating(false)
        unwatch()
        notifyBand("Đã đến nơi", "")
        bandApp.end("Đã đến nơi", buzz: true)
    }

    private func reroute(_ fix: Fix) {
        guard !rerouting, Date().timeIntervalSince(lastReroute) > 8, let old = plan, !location.isSimulating else { return }
        rerouting = true
        lastReroute = Date()
        let current = generation
        let stops = Array(old.stops.dropFirst(min(passedStops, old.stops.count - 1)))
        Task {
            defer { rerouting = false }
            do {
                let found = try await Valhalla.routes(from: fix.coord, heading: fix.speed > 2 ? fix.course : nil, stops: stops, destination: old.destination,
                                                      mode: old.mode, options: settings.options, alternates: false)
                guard generation == current, phase == .navigating, let plan = found.first else { return }
                // Khúc đường đánh số theo tuyến nên tuyến mới phải tải lại.
                chunks = [:]
                tripID = UUID().uuidString
                passedStops = 0
                message = nil
                use(plan)
                voice.say([Speech(text: "Đã tính lại đường", urgent: true)])
            } catch {
                guard generation == current else { return }
                message = "Đang lệch tuyến, chưa tính lại được: \(error.localizedDescription)"
            }
        }
    }

    // MARK: dữ liệu dọc tuyến

    private func loadSpeeds(_ plan: RoutePlan) {
        let current = generation
        Task {
            for attempt in 0..<3 {
                if let spans = try? await Valhalla.speeds(for: plan, options: settings.options) {
                    guard generation == current else { return }
                    self.plan?.speeds = spans
                    if let updated = self.plan { guidance?.setSpeeds(updated.speeds) }
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 10_000_000_000)
                guard generation == current else { return }
            }
        }
    }

    /// Luôn có sẵn khúc hiện tại và hai khúc kế (khoảng 8 km).
    private func loadChunks(along: Double) {
        guard loader == nil else { return }
        let now = Int(along / Overpass.chunkLength), count = Overpass.chunkCount(line.length)
        guard let wanted = (now..<min(count, now + 3)).first(where: { chunks[$0] == nil && (chunkRetry[$0] ?? .distantPast) < Date() }) else { return }
        let current = generation, line = line
        loader = Task {
            do {
                let chunk = try await Overpass.load(line, chunk: wanted)
                guard generation == current else { return }
                chunks[wanted] = chunk
                refreshHazards()
            } catch {
                guard generation == current else { return }
                chunkRetry[wanted] = Date().addingTimeInterval(20)
            }
            loader = nil
        }
    }

    private func refreshHazards() {
        hazards = chunks.keys.sorted().flatMap { chunks[$0]?.hazards ?? [] }
    }

    /// Tải cả tuyến để đi khi không có mạng.
    func download(_ plan: RoutePlan) {
        guard offlineProgress == nil else { return }
        offlineProgress = 0
        Task {
            defer { offlineProgress = nil }
            var plan = plan
            let line = Line(plan.shape), count = Overpass.chunkCount(line.length)
            do {
                if plan.mode.isMotor { plan.speeds = try await Valhalla.speeds(for: plan, options: settings.options) }
                var chunks: [Int: RoadChunk] = [:]
                for index in 0..<count {
                    chunks[index] = try await Overpass.load(line, chunk: index)
                    offlineProgress = Double(index + 1) / Double(count)
                }
                Store.save(SavedTrip(id: UUID().uuidString, name: plan.destination, date: Date(), plan: plan, chunks: chunks))
                message = "Đã lưu chuyến tới \(plan.destination)."
            } catch {
                message = "Chưa tải xong chuyến: \(error.localizedDescription)"
            }
        }
    }

    // MARK: vòng tay

    private func sendBand(_ out: Guidance.Output, fix: Fix, along: Double) {
        var nav = BandNavMessage()
        let lost = offRoute
        // Đang lạc: mũi tên chỉ hướng quay về tuyến, không bao giờ là chỗ rẽ kế tiếp.
        nav.icon = lost ? Self.arrow(Geo.turn(heading, Geo.bearing(fix.coord, line.coord(at: along)))) : out.next?.icon ?? "up"
        nav.distance = Format.distance(lost ? (tracker?.offset ?? 0) : out.toNext)
        nav.road = lost ? "Đi về phía tuyến" : (out.next.map { $0.road.isEmpty ? $0.action : $0.road } ?? "")
        nav.eta = "Den " + Format.clock(Date().addingTimeInterval(out.eta))
        nav.remaining = Format.distance(out.remaining)
        nav.speed = Int((fix.speed * 3.6).rounded())
        nav.limit = out.limit
        nav.over = out.over
        nav.buzz = out.buzz
        if out.over { nav.alert = ("warn", "Quá tốc độ", "") } else if let hazard = out.hazard, hazard.showsOnBand(toTurn: out.next == nil ? nil : out.toNext) {
            nav.alert = (hazard.bandIcon, hazard.bandTitle, Format.distance(out.toHazard))
        }
        switch settings.bandMode {
        case .app:
            var map: [Int]?
            if settings.bandMap {
                let ahead = BandMap.metersAhead(speed: fix.speed, toTurn: out.next == nil ? nil : out.toNext)
                // Trên tuyến thì vẽ vị trí đã bám đường, cho tuyến không nhảy ngang.
                let here = (tracker?.offset ?? 99) < 25 ? line.coord(at: along) : fix.coord
                map = BandMap.segments(at: here, heading: heading, metersAhead: ahead, route: line.slice(along - ahead * 0.35, along + ahead * 1.6),
                                       roads: roads(near: along))
            }
            bandApp.show(nav, map: map)
        case .notify:
            guard out.buzz > 0 else { return }
            let title = nav.alert.map { $0.text } ?? "\(nav.distance) \(out.next?.action ?? "")"
            notifyBand(title, nav.road)
        case .off: break
        }
    }

    static func arrow(_ turn: Double) -> String {
        switch turn {
        case -45...45: "up"
        case 45..<135: "r"
        case -135..<(-45): "l"
        default: "ur"
        }
    }

    // MARK: mất GPS

    /// Trong hầm không có vị trí mới: phải nói rõ, không để số cũ trông như đang chạy.
    private func watch() {
        lastFixAt = Date()
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkGPS() }
        }
    }

    private func unwatch() {
        watchdog?.invalidate()
        watchdog = nil
        gpsLost = false
        offRoute = false
    }

    private func checkGPS() {
        guard phase == .navigating, !gpsLost, Date().timeIntervalSince(lastFixAt) > 6 else { return }
        gpsLost = true
        voice.say([Speech(text: "Mất tín hiệu định vị")])
        guard settings.bandMode == .app else { return }
        var nav = BandNavMessage()
        nav.icon = output.next?.icon ?? "up"
        nav.distance = "--"
        nav.road = output.next?.road ?? ""
        nav.alert = ("warn", "Mất GPS", "")
        nav.buzz = 1
        bandApp.show(nav, map: [])
    }

    private func roads(near along: Double) -> [Road] {
        let index = Int(along / Overpass.chunkLength), into = along - Double(index) * Overpass.chunkLength
        var list = chunks[index]?.roads ?? []
        if into > Overpass.chunkLength - 800 { list += chunks[index + 1]?.roads ?? [] }
        if into < 300, index > 0 { list += chunks[index - 1]?.roads ?? [] }
        return list
    }

    /// Cách dự phòng: thông báo iOS, Mi Fitness tự chuyển sang vòng.
    private func notifyBand(_ title: String, _ body: String) {
        guard settings.bandMode == .notify, title + body != lastNotification else { return }
        lastNotification = title + body
        let content = UNMutableNotificationContent()
        content.title = BandText.ascii(title)
        content.body = BandText.ascii(body)
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "nav", content: content, trigger: nil))
    }

    var bandPreview: (position: Coord, along: Double)? { tracker.map { (line.coord(at: $0.along), $0.along) } }
}
