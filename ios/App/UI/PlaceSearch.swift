import Combine
import MapKit

@MainActor
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var text = "" { didSet { if text != oldValue { changed() } } }
    @Published private(set) var suggestions: [MKLocalSearchCompletion] = []
    @Published private(set) var results: [Place] = []
    @Published private(set) var recents: [Place] = Store.load("recents.json", [Place].self) ?? []
    @Published private(set) var busy = false
    @Published var error: String?

    private let completer = MKLocalSearchCompleter()
    private var task: Task<Void, Never>?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func near(_ c: Coord?) {
        guard let c else { return }
        completer.region = MKCoordinateRegion(center: c.cl, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
    }

    private func changed() {
        results = []
        error = nil
        let query = text.trimmingCharacters(in: .whitespaces)
        if query.isEmpty { suggestions = []; completer.cancel() } else if MapLink.looksLike(query) { suggestions = []; link(query) } else { completer.queryFragment = query }
    }

    private func link(_ text: String) {
        task?.cancel()
        busy = true
        task = Task {
            let place = await MapLink.resolve(text)
            guard !Task.isCancelled else { return }
            busy = false
            if let place { results = [place] } else { error = "Không đọc được vị trí từ link này." }
        }
    }

    func submit() { run(MKLocalSearch.Request(), query: text) }
    func category(_ query: String) { run(MKLocalSearch.Request(), query: query) }

    func choose(_ item: MKLocalSearchCompletion, then done: @escaping (Place) -> Void) {
        Task {
            busy = true
            defer { busy = false }
            guard let found = try? await MKLocalSearch(request: .init(completion: item)).start().mapItems.first else {
                error = "Không mở được địa điểm này."
                return
            }
            done(place(found))
        }
    }

    private func run(_ request: MKLocalSearch.Request, query: String) {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty, !MapLink.looksLike(query) else { return }
        request.naturalLanguageQuery = query
        request.region = completer.region
        task?.cancel()
        busy = true
        error = nil
        task = Task {
            let found = try? await MKLocalSearch(request: request).start().mapItems
            guard !Task.isCancelled else { return }
            busy = false
            suggestions = []
            results = (found ?? []).prefix(20).map(place)
            if results.isEmpty { error = "Không tìm thấy kết quả." }
        }
    }

    private func place(_ item: MKMapItem) -> Place {
        let c = item.placemark.coordinate
        return Place(name: item.name ?? "Điểm đã chọn", detail: item.placemark.title ?? "", lat: c.latitude, lon: c.longitude)
    }

    func remember(_ place: Place) {
        recents = Array(([place] + recents.filter { Geo.distance($0.coord, place.coord) > 30 }).prefix(12))
        Store.save(recents, "recents.json")
    }

    func forgetRecents() {
        recents = []
        Store.save(recents, "recents.json")
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { if !text.isEmpty { suggestions = completer.results } }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {}
}
