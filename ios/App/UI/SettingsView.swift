import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var session: NavSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { NavigationLink { BandSettings(session: session) } label: { Label("Vòng tay", systemImage: "applewatch") }
                    NavigationLink { TripsView(session: session, close: { dismiss() }) } label: { Label("Chuyến đã lưu", systemImage: "arrow.down.circle") } }
                Section("Tuyến đường") {
                    Toggle("Tránh cao tốc", isOn: $session.settings.options.avoidHighways)
                    Toggle("Tránh đường thu phí", isOn: $session.settings.options.avoidTolls)
                    Toggle("Xe máy được vào cao tốc", isOn: $session.settings.options.motorbikeOnHighway)
                    Text("Ở Việt Nam để tắt. Ở Nhật chỉ bật khi đi xe trên 125cc.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Cảnh báo") {
                    Toggle("Giọng nói tiếng Việt", isOn: $session.settings.voice)
                    Toggle("Đọc khi đổi giới hạn tốc độ", isOn: $session.settings.guidance.announceLimits)
                    Toggle("Đọc camera, biển báo", isOn: $session.settings.guidance.announceHazards)
                    Toggle("Hiện đèn giao thông", isOn: $session.settings.guidance.showLights)
                    Stepper("Báo khi quá \(session.settings.guidance.overspeedTolerance) km/h", value: $session.settings.guidance.overspeedTolerance, in: 0...20)
                    Picker("Khi bản đồ không có tốc độ", selection: $session.settings.guidance.fallbackLimit) {
                        Text("Không cảnh báo").tag(0)
                        ForEach([30, 40, 50, 60, 70, 80], id: \.self) { Text("Coi như \($0)").tag($0) }
                    }
                }
                Section {
                    Text("Dữ liệu tốc độ, camera và biển báo do cộng đồng OpenStreetMap ghi, có thể thiếu hoặc cũ. Luôn theo biển báo thật trên đường.").font(.footnote)
                    NavigationLink("Ghi công và giấy phép") { CreditsView() }
                }
            }
            .navigationTitle("Cài đặt").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Xong") { dismiss() } }
        }
    }
}

struct BandSettings: View {
    @ObservedObject var session: NavSession
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var link: BandLink
    @EnvironmentObject private var band: BandApp
    @State private var picking = false
    @State private var typing = false
    @State private var hex = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Picker("Cách hiện trên vòng", selection: $session.settings.bandMode) { ForEach(BandMode.allCases) { Text($0.title).tag($0) } }
                if session.settings.bandMode == .notify {
                    Text("Vòng nhận chữ qua thông báo của iPhone, không có bản đồ. Mở Mi Fitness > Thông báo ứng dụng, bật Dẫn Đường.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if session.settings.bandMode == .app {
                Section("1. Thêm vòng") {
                    if let name = model.bandName {
                        LabeledContent(name, value: link.state.text)
                        if let info = link.deviceInfo { LabeledContent("Phần mềm vòng", value: info.firmware) }
                        if let battery = link.battery { LabeledContent("Pin", value: "\(battery)%") }
                        Button(link.state == .ready ? "Ngắt kết nối" : "Kết nối") { if link.state == .ready { link.stop() } else { model.connectBand() } }
                    }
                    Button(model.bandName == nil ? "Chọn thư mục Mi Fitness" : "Đọc lại khoá") { picking = true }
                    Button("Nhập khoá bằng tay") { typing = true }
                    if let error { Text(error).foregroundStyle(.red) }
                    Text("Ghép vòng với Mi Fitness trước và để nó đồng bộ một lần. Trong cửa sổ chọn: Trên iPhone > Mi Fitness > Mở. Sau đó vuốt tắt hẳn Mi Fitness, vì vòng chỉ giữ một kết nối.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("2. Cài app lên vòng") {
                    switch band.install {
                    case .unknown: Text("Kết nối vòng để kiểm tra.")
                    case .missing: Text("Vòng chưa có app.")
                    case .outdated: Text("Có bản mới cho vòng.")
                    case .installed: Label("Đã cài", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .sending(let p): ProgressView(value: p) { Text(p < 1 ? "Đang gửi \(Int(p * 100))%" : "Vòng đang cài…") }
                    case .failed(let why): Text(why).foregroundStyle(.red)
                    }
                    Button(band.install == .installed ? "Cài lại" : "Cài app lên vòng") { Task { await band.installBundled() } }.disabled(link.state != .ready || isSending)
                    Button("Mở app trên vòng") { band.launch() }.disabled(link.state != .ready)
                    if band.bandAppOpen { Label("App trên vòng đã trả lời", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                    Text("Giữ iPhone mở màn hình này và để vòng sát máy khi cài. Vòng không có nút gỡ app lẻ, muốn gỡ phải đặt lại vòng.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Bản đồ trên vòng") {
                    Toggle("Hiện bản đồ", isOn: $session.settings.bandMap)
                    Picker("Làm mới", selection: $session.settings.mapInterval) { Text("1 giây").tag(1.0); Text("2 giây").tag(2.0); Text("3 giây").tag(3.0) }
                    Text("Chọn 2 hoặc 3 giây nếu vòng giật hoặc hao pin.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Nhật ký") {
                    ForEach(Array(link.log.suffix(30).enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()).textSelection(.enabled) }
                    Button("Sao chép nhật ký") { UIPasteboard.general.string = link.log.joined(separator: "\n") }.disabled(link.log.isEmpty)
                }
                if model.bandName != nil { Button("Quên vòng này", role: .destructive) { model.forgetBand() } }
            }
        }
        .navigationTitle("Vòng tay")
        .onChange(of: session.settings.bandMode) { _, mode in if mode == .app { model.connectBand() } else { link.stop() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            error = nil
            do { try model.importKey(from: try result.get()) } catch { self.error = error.localizedDescription }
        }
        .alert("Khoá của vòng", isPresented: $typing) {
            TextField("32 ký tự", text: $hex).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Lưu") { error = model.importKey(hex: hex) ? nil : "Khoá phải có đúng 32 ký tự 0-9, a-f."; hex = "" }
            Button("Huỷ", role: .cancel) { hex = "" }
        }
    }

    private var isSending: Bool { if case .sending = band.install { true } else { false } }
}

struct TripsView: View {
    @ObservedObject var session: NavSession
    let close: () -> Void
    @State private var trips = Store.trips()

    var body: some View {
        List {
            if trips.isEmpty { Text("Chưa có chuyến nào. Khi chọn tuyến, bấm nút tải xuống để lưu đường, tốc độ và biển báo dùng lúc mất mạng.") }
            ForEach(trips) { trip in
                Button { session.start(trip.plan, saved: trip); close() } label: {
                    VStack(alignment: .leading) {
                        Text(trip.name)
                        Text("\(trip.plan.mode.title) · \(Format.distance(Line(trip.plan.shape).length)) · \(trip.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { for i in $0 { Store.delete(trips[i]) }; trips = Store.trips() }
            if !trips.isEmpty { Text("Khi mất mạng app vẫn chỉ đường theo tuyến đã lưu, nhưng không tính lại được nếu đi lệch.").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Chuyến đã lưu")
    }
}

struct CreditsView: View {
    var body: some View {
        List {
            Link("© Những người đóng góp OpenStreetMap (ODbL)", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            Link("Tìm đường: Valhalla, máy chủ FOSSGIS e.V.", destination: URL(string: "https://valhalla.openstreetmap.de")!)
            Link("Đường phố, biển báo: Overpass API", destination: URL(string: "https://overpass-api.de")!)
            Text("Bản đồ nền và tìm địa điểm: Apple Maps")
            Link("Giao thức vòng: Freeband, © 2026 Mert Cobanov (MIT)", destination: URL(string: "https://github.com/rfivesix/freeband")!)
            if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8) {
                Text(text).font(.caption2.monospaced())
            }
            Text("App cá nhân, không liên quan tới Xiaomi, Google hay G Navigation.").font(.footnote)
        }
        .navigationTitle("Ghi công")
    }
}
