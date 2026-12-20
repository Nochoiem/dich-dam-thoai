import MapKit
import SwiftUI
import UIKit

struct RootView: View {
    @ObservedObject var session: NavSession
    @ObservedObject var location: LocationSource
    @ObservedObject var search: PlaceSearch
    @EnvironmentObject private var link: BandLink

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var following = true
    @State private var showSettings = false
    @State private var searching = false
    @State private var pinned: Place?

    var body: some View {
        ZStack {
            map
            switch session.phase {
            case .navigating, .arrived: NavigationOverlay(session: session, following: $following)
            case .choosing: VStack { Spacer(); RouteChooser(session: session) }
            default: home
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView(session: session) }
        .sheet(isPresented: $searching) {
            SearchView(search: search, near: location.last?.coord) { place in
                searching = false
                go(to: place)
            }
        }
        .onChange(of: session.phase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .navigating
            following = true
            if phase == .idle { pinned = nil; camera = .userLocation(fallback: .automatic) }
            if phase == .choosing { showWholeRoute() }
        }
        .onChange(of: session.fix?.time) { if session.phase == .navigating, following { follow() } }
        .onChange(of: following) { _, on in if on, session.phase == .navigating { follow() } }
    }

    // MARK: bản đồ

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                ForEach(Array(session.plans.enumerated()), id: \.offset) { index, plan in
                    if index != session.selected { MapPolyline(coordinates: plan.shape.map(\.cl)).stroke(.gray, lineWidth: 6) }
                }
                if session.plans.indices.contains(session.selected) {
                    MapPolyline(coordinates: session.plans[session.selected].shape.map(\.cl)).stroke(.blue, lineWidth: 8)
                }
                if let plan = session.plan {
                    MapPolyline(coordinates: plan.shape.map(\.cl)).stroke(.blue, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                    ForEach(visibleHazards) { hazard in
                        Annotation(hazard.title, coordinate: hazard.coord.cl) {
                            Image(systemName: hazard.symbol).font(.caption.bold()).foregroundStyle(.black).padding(6)
                                .background(hazard.kind == .camera || hazard.kind == .ban ? .red : .yellow, in: Circle())
                        }
                        .annotationTitles(.hidden)
                    }
                    if let end = plan.shape.last { Marker(plan.destination, systemImage: "flag.checkered", coordinate: end.cl).tint(.green) }
                }
                if let pinned, session.plan == nil { Marker(pinned.name, coordinate: pinned.coord.cl) }
                if session.phase == .navigating, let fix = session.fix {
                    Annotation("", coordinate: fix.coord.cl) {
                        Image(systemName: "location.north.circle.fill").font(.system(size: 38)).foregroundStyle(.white, .blue)
                            .rotationEffect(.degrees(following ? 0 : session.heading)).shadow(radius: 3)
                    }
                } else { UserAnnotation() }
            }
            .mapStyle(.standard(elevation: .flat, showsTraffic: true))
            .mapControls { MapCompass() }
            .onMapCameraChange { if session.phase == .navigating, camera.positionedByUser { following = false } }
            .gesture(LongPressGesture(minimumDuration: 0.5).sequenced(before: DragGesture(minimumDistance: 0)).onEnded { value in
                guard session.phase == .idle, case .second(true, let drag?) = value, let c = proxy.convert(drag.location, from: .local) else { return }
                go(to: Place(name: "Điểm đã chọn", detail: String(format: "%.5f, %.5f", c.latitude, c.longitude), lat: c.latitude, lon: c.longitude))
            })
        }
        .ignoresSafeArea()
    }

    /// Chỉ vẽ biển báo gần chỗ đang đi để bản đồ nhẹ.
    private var visibleHazards: [Hazard] {
        let at = session.bandPreview?.along ?? 0
        return session.hazards.filter { $0.along > at - 100 && $0.along < at + 3000 && $0.kind != .light }
    }

    private func follow() {
        guard let fix = session.fix else { return }
        let distance = min(1400, max(450, fix.speed * 40))
        withAnimation(.linear(duration: 0.8)) {
            camera = .camera(MapCamera(centerCoordinate: ahead(of: fix.coord, by: distance * 0.16), distance: distance, heading: session.heading, pitch: 45))
        }
    }

    /// Đẩy tâm bản đồ lên trước để thấy đường phía trước nhiều hơn.
    private func ahead(of c: Coord, by meters: Double) -> CLLocationCoordinate2D {
        let angle = session.heading * .pi / 180
        return Coord(c.lat + cos(angle) * meters / Geo.metersPerDegree,
                     c.lon + sin(angle) * meters / (Geo.metersPerDegree * cos(c.lat * .pi / 180))).cl
    }

    private func showWholeRoute() {
        let points = session.plans.flatMap(\.shape)
        guard let first = points.first else { return }
        var rect = MKMapRect(origin: MKMapPoint(first.cl), size: .init())
        for p in points { rect = rect.union(MKMapRect(origin: MKMapPoint(p.cl), size: .init())) }
        camera = .rect(MKMapRect(x: rect.minX - rect.width * 0.2, y: rect.minY - rect.height * 0.2, width: rect.width * 1.4, height: rect.height * 1.9))
    }

    private func go(to place: Place) {
        pinned = place
        search.remember(place)
        session.findRoutes(to: place)
    }

    // MARK: màn hình chờ

    private var home: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button { search.near(location.last?.coord); searching = true } label: {
                    Label("Bạn muốn đi đâu?", systemImage: "magnifyingglass").frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape.fill").padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
                .accessibilityLabel("Cài đặt")
            }
            .foregroundStyle(.primary)
            BandBadge(mode: session.settings.bandMode) { showSettings = true }
            Spacer()
            if let message = session.message { Text(message).padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            if location.status == .denied || location.status == .restricted {
                Link("Bật quyền Vị trí trong Cài đặt", destination: URL(string: UIApplication.openSettingsURLString)!)
                    .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
            if session.phase == .loading { ProgressView("Đang tìm đường…").padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) }
            ModePicker(mode: $session.settings.mode)
        }
        .padding()
    }
}

struct ModePicker: View {
    @Binding var mode: TravelMode
    var body: some View {
        HStack(spacing: 6) {
            ForEach(TravelMode.allCases) { item in
                Button { mode = item } label: {
                    VStack(spacing: 4) { Image(systemName: item.symbol).font(.title3); Text(item.title).font(.caption) }
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(mode == item ? Color.blue : .clear, in: RoundedRectangle(cornerRadius: 11))
                        .foregroundStyle(mode == item ? .white : .primary)
                }
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(5).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
    }
}

struct BandBadge: View {
    let mode: BandMode
    var open: () -> Void = {}
    @EnvironmentObject private var link: BandLink
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if mode == .app {
            Button(action: open) {
                HStack(spacing: 8) {
                    Circle().fill(link.state == .ready ? .green : .orange).frame(width: 9, height: 9)
                    Text(model.bandName == nil ? "Chưa thêm vòng. Chạm để cài đặt." : link.state.text).font(.footnote).lineLimit(2).multilineTextAlignment(.leading)
                    if let battery = link.battery, link.state == .ready { Text("\(battery)%").font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(.regularMaterial, in: Capsule())
            }
            .foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct RouteChooser: View {
    @ObservedObject var session: NavSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(session.destination?.name ?? "").font(.headline).lineLimit(2)
                Spacer()
                Button { session.cancelChoice() } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .foregroundStyle(.secondary).accessibilityLabel("Đóng")
            }
            ForEach(Array(session.plans.enumerated()), id: \.offset) { index, plan in
                Button { session.selected = index } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Format.duration(plan.duration)).font(.title3.bold())
                            Text([Format.distance(Line(plan.shape).length), plan.hasHighway ? "có cao tốc" : nil, plan.hasToll ? "có thu phí" : nil].compactMap { $0 }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if index == session.selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue).font(.title3) }
                    }
                    .padding(12)
                    .background(index == session.selected ? Color.blue.opacity(0.14) : Color.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }
                .foregroundStyle(.primary)
            }
            if let message = session.message { Text(message).font(.footnote) }
            HStack(spacing: 10) {
                Button { if let plan = current { session.start(plan) } } label: { Text("Bắt đầu").bold().frame(maxWidth: .infinity).padding(.vertical, 6) }
                    .buttonStyle(.borderedProminent)
                Button { if let plan = current { session.start(plan, simulateSpeed: plan.mode == .walk ? 3 : 11) } } label: { Image(systemName: "play.circle").padding(.vertical, 6) }
                    .buttonStyle(.bordered).accessibilityLabel("Chạy mô phỏng")
                Button { if let plan = current { session.download(plan) } } label: {
                    if let progress = session.offlineProgress { Text("\(Int(progress * 100))%").padding(.vertical, 6) } else { Image(systemName: "arrow.down.circle").padding(.vertical, 6) }
                }
                .buttonStyle(.bordered).disabled(session.offlineProgress != nil).accessibilityLabel("Tải để đi không cần mạng")
            }
        }
        .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20)).padding(10)
    }

    private var current: RoutePlan? { session.plans.indices.contains(session.selected) ? session.plans[session.selected] : nil }
}

struct NavigationOverlay: View {
    @ObservedObject var session: NavSession
    @Binding var following: Bool
    @State private var confirming = false

    var body: some View {
        VStack(spacing: 10) {
            instruction
            if let sign = session.output.next?.signText { signBoard(sign) }
            alert
            BandBadge(mode: session.settings.bandMode)
            Spacer()
            if let message = session.message { Text(message).font(.footnote).padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)) }
            HStack(alignment: .bottom) {
                speed
                Spacer()
                VStack(spacing: 10) {
                    round(session.settings.voice ? "speaker.wave.2.fill" : "speaker.slash.fill", "Giọng nói") { session.settings.voice.toggle(); if !session.settings.voice { session.voice.stop() } }
                    if !following { round("location.fill", "Về vị trí của tôi") { following = true } }
                }
            }
            bottom
        }
        .padding(12)
        .confirmationDialog("Dừng dẫn đường?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Dừng", role: .destructive) { session.stop() }
            Button("Đi tiếp", role: .cancel) {}
        }
    }

    private var instruction: some View {
        let out = session.output
        return HStack(spacing: 16) {
            Image(systemName: session.phase == .arrived ? "flag.checkered" : session.gpsLost ? "location.slash.fill" : session.offRoute ? "arrow.uturn.left" : out.next?.symbol ?? "arrow.up").font(.system(size: 44, weight: .bold)).frame(width: 60)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.phase == .arrived ? "Đã đến nơi" : session.gpsLost ? "Mất GPS" : session.rerouting ? "Đang tính lại…" : session.offRoute ? "Lệch tuyến" : Format.distance(out.toNext)).font(.system(size: 34, weight: .bold)).monospacedDigit()
                Text(session.phase == .arrived ? session.plan?.destination ?? "" : line(out)).font(.title3.weight(.medium)).lineLimit(2)
                if session.phase == .navigating, !session.offRoute, !session.gpsLost, let then = out.following, let next = out.next, then.along - next.along < 200 {
                    Label("rồi \(then.action)", systemImage: then.symbol).font(.subheadline).opacity(0.85)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white).padding(16)
        .background(session.phase == .arrived ? Color(red: 0.05, green: 0.45, blue: 0.25) : Color(red: 0.04, green: 0.24, blue: 0.5), in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private func line(_ out: Guidance.Output) -> String {
        if session.gpsLost { return "Đang chờ tín hiệu định vị" }
        if session.offRoute { return "Đi về phía đường màu xanh" }
        guard let next = out.next else { return "" }
        guard let street = next.streets.first, !next.isArrival else { return next.action.firstUppercased }
        return "\(next.action.firstUppercased) vào \(street)"
    }

    /// Biển chỉ dẫn ở nút giao, màu xanh như biển thật.
    private func signBoard(_ text: String) -> some View {
        Label(text, systemImage: "signpost.right.fill").font(.headline).foregroundStyle(.white).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color(red: 0, green: 0.42, blue: 0.24), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white, lineWidth: 2))
    }

    @ViewBuilder private var alert: some View {
        let out = session.output
        if session.phase == .navigating {
            if out.over, let limit = out.limit { banner("Quá tốc độ \(limit) km/h", "gauge.with.needle", "", .red, .white) }
            else if let hazard = out.hazard { banner(hazard.title, hazard.symbol, Format.distance(out.toHazard), .yellow, .black) }
        }
    }

    private func banner(_ text: String, _ symbol: String, _ trailing: String, _ color: Color, _ ink: Color) -> some View {
        HStack { Image(systemName: symbol); Text(text).bold().lineLimit(2); Spacer(); Text(trailing).bold().monospacedDigit() }
            .font(.title3).foregroundStyle(ink).padding(12).background(color, in: RoundedRectangle(cornerRadius: 12))
    }

    private var speed: some View {
        HStack(spacing: 10) {
            VStack(spacing: 0) {
                Text("\(Int(((session.fix?.speed ?? 0) * 3.6).rounded()))").font(.system(size: 34, weight: .bold)).monospacedDigit()
                    .foregroundStyle(session.output.over ? Color.red : .primary)
                Text("km/h").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 78, height: 70).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            if let limit = session.output.limit {
                Text("\(limit)").font(.system(size: 26, weight: .bold)).foregroundStyle(.black).frame(width: 62, height: 62)
                    .background(.white, in: Circle()).overlay(Circle().strokeBorder(.red, lineWidth: 7)).accessibilityLabel("Giới hạn \(limit)")
            }
        }
    }

    private var bottom: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(Format.clock(Date().addingTimeInterval(session.output.eta))).font(.title2.bold()).monospacedDigit()
                Text("\(Format.duration(session.output.eta)) · \(Format.distance(session.output.remaining))").foregroundStyle(.secondary)
            }
            Spacer()
            Button(session.phase == .arrived ? "Xong" : "Dừng") { if session.phase == .arrived { session.stop() } else { confirming = true } }
                .font(.headline).buttonStyle(.borderedProminent).tint(session.phase == .arrived ? .green : .red).controlSize(.large)
        }
        .padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.title3).frame(width: 50, height: 50).background(.regularMaterial, in: Circle()) }
            .foregroundStyle(.primary).accessibilityLabel(label)
    }
}

extension String {
    var firstUppercased: String { prefix(1).uppercased() + dropFirst() }
}
