import MapKit
import SwiftUI

struct SearchView: View {
    @ObservedObject var search: PlaceSearch
    let near: Coord?
    let choose: (Place) -> Void
    @FocusState private var focused: Bool
    private let quick = [("Xăng", "fuelpump.fill"), ("Bãi đỗ xe", "parkingsign"), ("Ăn uống", "fork.knife"), ("Cà phê", "cup.and.saucer.fill"),
                         ("Bệnh viện", "cross.fill"), ("ATM", "banknote"), ("Trạm sạc", "bolt.car.fill"), ("Khách sạn", "bed.double.fill")]

    var body: some View {
        NavigationStack {
            List {
                if let error = search.error { Text(error).foregroundStyle(.secondary) }
                if search.busy { ProgressView() }
                if search.text.isEmpty && search.results.isEmpty {
                    Section("Tìm nhanh gần đây") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(quick, id: \.0) { name, symbol in
                                    Button { focused = false; search.category(name) } label: { Label(name, systemImage: symbol) }.buttonStyle(.bordered)
                                }
                            }
                        }
                    }
                    if !search.recents.isEmpty {
                        Section {
                            ForEach(search.recents) { row($0, "clock") }
                        } header: {
                            HStack { Text("Đã đi gần đây"); Spacer(); Button("Xoá") { search.forgetRecents() }.font(.caption) }
                        }
                    }
                }
                ForEach(search.results) { row($0, "mappin.circle.fill") }
                if search.results.isEmpty {
                    ForEach(search.suggestions, id: \.self) { item in
                        Button { search.choose(item, then: choose) } label: { label(item.title, item.subtitle, "magnifyingglass") }
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                TextField("Địa điểm, địa chỉ, hoặc dán link Google Maps", text: $search.text)
                    .focused($focused).submitLabel(.search).onSubmit { search.submit() }.autocorrectionDisabled()
                    .padding(12).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal)
            }
            .navigationTitle("Tìm nơi đến").navigationBarTitleDisplayMode(.inline)
            .onAppear { search.text = ""; focused = true }
        }
    }

    private func row(_ place: Place, _ symbol: String) -> some View {
        Button { choose(place) } label: {
            HStack {
                label(place.name, place.detail, symbol)
                Spacer()
                if let near { Text(Format.distance(Geo.distance(near, place.coord))).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func label(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.blue)
            VStack(alignment: .leading) { Text(title); if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2) } }
        }
        .foregroundStyle(.primary)
    }
}
