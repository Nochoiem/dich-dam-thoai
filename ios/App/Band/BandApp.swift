import Combine
import Foundation

/// App "Dan Duong" trên vòng: cài, mở, và gửi hình chỉ đường. Giữ tối đa một hình chờ,
/// nên khi Bluetooth chậm vòng luôn nhận hình mới nhất chứ không dồn hàng.
@MainActor
final class BandApp: ObservableObject {
    struct Package: Decodable { let package: String; let versionCode: Int; let versionName: String }

    enum Install: Equatable { case unknown, missing, outdated, installed, sending(Double), failed(String) }

    @Published private(set) var install: Install = .unknown
    /// App trên vòng đã lên tiếng trong phiên này.
    @Published private(set) var bandAppOpen = false

    let link: BandLink
    let bundled: Package?
    private var app: BandAppInfo?
    private var pendingNav: BandNavMessage?
    private var pendingMap: [Int]?
    private var lastNav: BandNavMessage?
    private var lastNavAt = Date.distantPast
    private var lastMap: [Int]?
    private var lastMapAt = Date.distantPast
    private var busySince: Date?
    private var active = false
    private var timer: Timer?
    private var lastLaunch = Date.distantPast
    var mapInterval: TimeInterval = 1

    init(link: BandLink) {
        self.link = link
        bundled = Bundle.main.url(forResource: "bandapp", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Package.self, from: $0) }
        link.onReady = { [weak self] in MainActor.assumeIsolated { self?.linkReady() } }
        link.onAppCommand = { [weak self] command in MainActor.assumeIsolated { self?.handle(command) } }
    }

    private func linkReady() {
        bandAppOpen = false
        lastNav = nil
        lastMap = nil
        busySince = nil
        Task {
            await refresh()
            if active { launch() }
        }
    }

    // MARK: cài app

    func refresh() async {
        guard let bundled else { install = .failed("Thiếu tệp app vòng trong bản build."); return }
        do {
            let (_, body) = try await link.request(BandCommands.listApps()) { $0.varints[1] == 20 && ($0.varints[2] ?? 0) == 0 }
            let apps = BandCommands.apps(body)
            link.note("app trên vòng: \(apps.map { "\($0.package) v\($0.version)" }.joined(separator: ", "))")
            app = apps.first { $0.package == bundled.package }
            guard let app else { install = .missing; return }
            install = app.version > 0 && app.version < bundled.versionCode ? .outdated : .installed
        } catch {
            install = .failed("Không đọc được danh sách app trên vòng: \(error.localizedDescription)")
        }
    }

    func installBundled() async {
        guard let bundled, let url = Bundle.main.url(forResource: "bandapp", withExtension: "rpk"),
              let file = try? Data(contentsOf: url) else { install = .failed("Thiếu tệp app vòng trong bản build."); return }
        install = .sending(0)
        do {
            // Vòng đầy bộ nhớ có thể hỏng font và không ghép lại được: luôn chừa 20%.
            if let (reply, _) = try? await link.request(BandCommands.storage(), timeout: 5, match: { BandCommands.storageUsage($0) != nil }),
               let usage = BandCommands.storageUsage(reply), usage.total - usage.used - file.count < usage.total / 5 {
                throw BandLink.LinkError.notEnoughSpace
            }
            let (reply, _) = try await link.request(BandCommands.installApp(package: bundled.package, version: bundled.versionCode, size: file.count)) {
                $0.varints[1] == 20 && $0.varints[2] == 1
            }
            let code = Int(reply.message(22)?.message(3)?.varints[1] ?? 0)
            guard code == 0 else { throw BandLink.LinkError.rejected(code) }
            async let result = link.wait(timeout: 240) { $0.varints[1] == 20 && $0.varints[2] == 2 }
            do {
                try await link.uploadFile(kind: BandCommands.uploadKindApp, file: file) { [weak self] p in self?.install = .sending(p) }
            } catch {
                // Gói dở dang làm kẹt kênh gửi tệp: nối lại để lần thử sau sạch.
                link.reconnect("Gửi app bị gián đoạn, đang nối lại…")
                throw error
            }
            do {
                let (done, _) = try await result
                let status = Int(done.message(22)?.message(4)?.varints[1] ?? 0)
                guard status == 0 else { throw BandLink.LinkError.installFailed(status) }
            } catch BandLink.LinkError.timeout {
                link.note("vòng không báo kết quả cài, xem lại danh sách app")
            }
            await refresh()
        } catch {
            link.note("cài app: \(error.localizedDescription)")
            install = .failed(error.localizedDescription)
        }
    }

    func launch() {
        guard let app else { return }
        lastLaunch = Date()
        link.send(BandCommands.launchApp(app))
        link.send(BandCommands.phoneAppConnected(app))
        link.note("mở app trên vòng")
    }

    // MARK: nhận từ vòng

    private func handle(_ command: PBMessage) {
        guard let bundled else { return }
        switch command.varints[2] ?? 0 {
        case 6:
            guard let asking = BandCommands.askingApp(command), asking.package == bundled.package else { return }
            let known = BandAppInfo(package: asking.package, fingerprint: asking.fingerprint.isEmpty ? (app?.fingerprint ?? Data()) : asking.fingerprint,
                                    version: app?.version ?? 0, name: app?.name ?? asking.package)
            app = known
            link.send(BandCommands.phoneAppConnected(known))
            opened()
        case 9:
            guard let message = BandCommands.appMessage(command), message.package == bundled.package else { return }
            opened()
            if !active, let app { link.send(BandCommands.message(app, Data(#"{"t":"w"}"#.utf8))) }
        default: break
        }
    }

    /// App trên vòng vừa mở (hoặc hỏi lại): gửi lại toàn bộ hình.
    private func opened() {
        bandAppOpen = true
        if pendingNav == nil { pendingNav = lastNav }
        if pendingMap == nil { pendingMap = lastMap }
        lastNav = nil
        lastMap = nil
        flush()
    }

    // MARK: gửi hình

    func begin() {
        active = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
        launch()
    }

    func end(_ reason: String, buzz: Bool = false) {
        guard active else { return }
        active = false
        timer?.invalidate()
        timer = nil
        pendingNav = nil
        pendingMap = nil
        lastNav = nil
        lastMap = nil
        guard let app, let data = try? JSONSerialization.data(withJSONObject: ["t": "x", "r": BandText.ascii(reason), "b": buzz ? 1 : 0] as [String: Any]) else { return }
        link.send(BandCommands.message(app, data))
    }

    func show(_ nav: BandNavMessage, map: [Int]?) {
        var next = nav
        // Rung không được mất khi hình cũ bị hình mới thay trước lúc gửi.
        if let waiting = pendingNav { next.buzz = max(next.buzz, waiting.buzz) }
        pendingNav = next
        if let map { pendingMap = map }
        flush()
    }

    private func flush() {
        guard active, let app, link.state == .ready else { return }
        let now = Date()
        guard link.isIdle else {
            if let since = busySince, now.timeIntervalSince(since) > 12 {
                busySince = nil
                link.reconnect("Vòng ngừng nhận dữ liệu, đang nối lại…")
            } else if busySince == nil { busySince = now }
            return
        }
        busySince = nil
        // Vòng báo mất kết nối sau 12 giây im lặng, nên vẫn gửi lại hình cũ mỗi 4 giây.
        if let nav = pendingNav ?? (now.timeIntervalSince(lastNavAt) > 4 ? lastNav : nil) {
            pendingNav = nil
            if nav != lastNav || nav.buzz > 0 || now.timeIntervalSince(lastNavAt) > 4 {
                link.send(BandCommands.message(app, nav.encoded()))
                lastNavAt = now
                lastNav = nav
                lastNav?.buzz = 0
                return
            }
        }
        if let map = pendingMap, map != lastMap, now.timeIntervalSince(lastMapAt) >= mapInterval,
           let data = try? JSONSerialization.data(withJSONObject: ["t": "m", "p": map] as [String: Any]) {
            pendingMap = nil
            lastMap = map
            lastMapAt = now
            link.send(BandCommands.message(app, data))
        }
    }
}

struct BandNavMessage: Equatable {
    var icon = "up"
    var distance = ""
    var road = ""
    var eta = ""
    var remaining = ""
    var speed: Int?
    var limit: Int?
    var over = false
    var alert: (icon: String, text: String, distance: String)?
    /// 0 không rung, 1 ngắn, 2 dài.
    var buzz = 0

    static func == (a: Self, b: Self) -> Bool {
        a.icon == b.icon && a.distance == b.distance && a.road == b.road && a.eta == b.eta && a.remaining == b.remaining
            && a.speed == b.speed && a.limit == b.limit && a.over == b.over && a.buzz == b.buzz
            && a.alert?.icon == b.alert?.icon && a.alert?.text == b.alert?.text && a.alert?.distance == b.alert?.distance
    }

    func encoded() -> Data {
        var object: [String: Any] = ["t": "n", "i": icon, "d": distance, "r": BandText.ascii(road), "e": eta, "k": remaining, "s": speed ?? -1]
        if let limit { object["l"] = limit }
        if over { object["o"] = 1 }
        if buzz > 0 { object["b"] = buzz }
        if let alert { object["a"] = [alert.icon, BandText.ascii(alert.text), alert.distance] }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}

/// Font của Band 8 Pro không có chữ có dấu hay kanji: bỏ dấu tiếng Việt, đổi tiếng Nhật sang romaji.
enum BandText {
    static func ascii(_ text: String) -> String {
        let latin = containsCJK(text) ? romaji(text) : text
        let plain = latin.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
            .applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripCombiningMarks, reverse: false) ?? latin
        let kept = plain.unicodeScalars.map { $0.value >= 32 && $0.value < 127 ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
    }

    static func romaji(_ text: String) -> String {
        let source = text as CFString
        let tokenizer = CFStringTokenizerCreate(nil, source, CFRange(location: 0, length: CFStringGetLength(source)),
                                                kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale)
        var words: [String] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            if let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String {
                words.append(latin)
            }
        }
        return words.isEmpty ? text : words.joined(separator: " ").capitalized
    }
}
