import SwiftUI

/// The places the watch has learned (it sends them every 15 minutes and at every arrival / departure).
final class PlacesStore: ObservableObject {
    static let shared = PlacesStore()

    @Published private(set) var book = PlaceBook.decode(UserDefaults.standard.data(forKey: PlaceBook.key)) ?? PlaceBook()
    @Published private(set) var updated = UserDefaults.standard.double(forKey: "placeBookAt")

    /// from the watch (any thread)
    func receive(_ data: Data) {
        guard let b = PlaceBook.decode(data) else { return }
        DispatchQueue.main.async {
            self.book = b
            self.updated = Date().timeIntervalSince1970
            UserDefaults.standard.set(data, forKey: PlaceBook.key)
            UserDefaults.standard.set(self.updated, forKey: "placeBookAt")
        }
    }

    /// your names, sent to the watch with the lamp settings
    var names: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: PlaceBook.namesKey) as? [String: String] ?? [:] }
        set {
            UserDefaults.standard.set(newValue, forKey: PlaceBook.namesKey)
            for i in book.places.indices { book.places[i].name = newValue[book.places[i].id] }
            GestureLab.shared.pushLamp()
        }
    }
}

struct PlacesView: View {
    @ObservedObject private var store = PlacesStore.shared
    @State private var renaming: String?
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                if store.book.places.isEmpty {
                    Text("Nothing learned yet. The watch notices a place once you stay 10 minutes within about 150 m.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.book.places.sorted { $0.total > $1.total }) { p in row(p) }
            } header: {
                Text("Learned by the watch")
            } footer: {
                Text("Home: where you spend your nights (at least 2 h between 00 and 06). Work: the place, other than home, of your weekday daytime (at least 3 h between 08 and 18, on 2 days or more). Tap a place to name it." +
                     (store.updated > 0 ? " Updated \(Date(timeIntervalSince1970: store.updated).formatted(date: .abbreviated, time: .shortened))." : ""))
            }
        }
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Name this place", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                if let id = renaming {
                    var n = store.names
                    let clean = newName.trimmingCharacters(in: .whitespaces)
                    n[id] = clean.isEmpty ? nil : clean
                    store.names = n
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func row(_ p: Place) -> some View {
        let b = store.book
        return Button {
            newName = p.name ?? ""
            renaming = p.id
        } label: {
            HStack(spacing: 12) {
                Text(b.symbol(p)).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(b.label(p)).font(.headline).foregroundStyle(Color.primary)
                    Text("\(hours(p.total)) in all · nights \(hours(p.night)) · weekdays \(hours(p.weekdayDay)) · \(p.visits) visits")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("last \(Date(timeIntervalSince1970: p.lastSeen).formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination: URL(string: "http://maps.apple.com/?ll=\(p.lat),\(p.lon)&q=\(b.label(p).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")")!) {
                    Image(systemName: "map")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func hours(_ s: Double) -> String {
        s >= 3600 ? String(format: "%.1f h", s / 3600) : "\(Int(s / 60)) min"
    }
}
