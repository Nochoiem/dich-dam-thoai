import SwiftUI

@main
struct BandNavApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(session: model.session, location: model.location, search: model.search)
                .environmentObject(model)
                .environmentObject(model.link)
                .environmentObject(model.band)
                .task { model.launch() }
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let link = BandLink()
    let band: BandApp
    let location = LocationSource()
    let session: NavSession
    let search = PlaceSearch()
    @Published private(set) var bandName: String?

    init() {
        band = BandApp(link: link)
        session = NavSession(location: location, bandApp: band)
        bandName = Vault.get("band-name")
    }

    var hasKey: Bool { Vault.get("band-keys") != nil }

    func launch() {
        if Demo.run(self) { return }
        location.ask()
        if session.settings.bandMode == .app { connectBand() }
    }

    func connectBand() {
        let keys = (Vault.get("band-keys") ?? "").split(separator: ",").map { BandKey(hex: String($0)).data }
        link.start(keys: keys, macSuffix: Vault.get("band-mac"))
    }

    /// Đọc khoá từ thư mục Mi Fitness trong ứng dụng Tệp.
    func importKey(from folder: URL) throws {
        let groups = BandKey.groupedByBand(try KeyLoader.load(from: folder))
        guard let group = groups.first(where: { BandKey.bestName($0).localizedCaseInsensitiveContains("8 Pro") }) ?? groups.first else { return }
        save(keys: group.map(\.hex), mac: group.compactMap(\.macSuffix).first, name: BandKey.bestName(group))
    }

    func importKey(hex raw: String) -> Bool {
        let hex = raw.lowercased().filter(\.isHexDigit)
        guard hex.count == 32 else { return false }
        save(keys: [hex], mac: nil, name: "Vòng Xiaomi")
        return true
    }

    private func save(keys: [String], mac: String?, name: String) {
        Vault.set(keys.joined(separator: ","), for: "band-keys")
        if let mac { Vault.set(mac, for: "band-mac") } else { Vault.remove("band-mac") }
        Vault.set(name, for: "band-name")
        bandName = name
        connectBand()
    }

    func forgetBand() {
        link.stop()
        ["band-keys", "band-mac", "band-name"].forEach(Vault.remove)
        bandName = nil
    }
}
