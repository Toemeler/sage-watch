import Foundation
import WatchConnectivity

/// Where you are, live, from the probe's GPS fixes (`PlaceTracker`), and the places learned so far (`PlaceBook`,
/// kept on the watch, sent to the iPhone). Arrivals and departures go into the event log ("place").
final class PlaceWatch: ObservableObject {
    static let shared = PlaceWatch()

    /// for the watch screen: "🏠 Home · 2 h 10", "🚶 → Work 1.2 km", "🚗 3.4 km from Home"
    @Published private(set) var status = ""

    private var book: PlaceBook
    private var tracker = PlaceTracker()
    private var lastSave = Date()
    private var lastSend = Date.distantPast
    private var lastFix: (lat: Double, lon: Double)?

    private init() {
        book = PlaceBook.decode(UserDefaults.standard.data(forKey: PlaceBook.key)) ?? PlaceBook()
    }

    /// one GPS fix (main thread: the location manager's delegate)
    func fix(t: Double, lat: Double, lon: Double, accuracy: Double, speed: Double) {
        let events = tracker.fix(t: t, lat: lat, lon: lon, accuracy: accuracy, speed: speed, book: &book)
        if accuracy >= 0, accuracy <= PlaceTracker.maxAccuracy { lastFix = (lat, lon) }
        for e in events {
            switch e {
            case .arrived(let id, let at):
                DataProbe.shared.log("place", "arrived \(name(id)) (since \(Self.clock(at)))")
            case .left(let id, let at):
                DataProbe.shared.log("place", "left \(name(id)) at \(Self.clock(at))")
            }
        }
        if !events.isEmpty || Date().timeIntervalSince(lastSave) > 300 { save() }
        if !events.isEmpty || Date().timeIntervalSince(lastSend) > 900 { send() }
        publish(now: t)
    }

    /// names from the iPhone: [place id: name] (main thread)
    func setNames(_ names: [String: String]) {
        var changed = false
        for i in book.places.indices {
            let n = names[book.places[i].id]
            if book.places[i].name != n { book.places[i].name = n; changed = true }
        }
        if changed { save(); send(); publish(now: Date().timeIntervalSince1970) }
    }

    private func name(_ id: String) -> String {
        book.places.first { $0.id == id }.map(book.label) ?? "a place"
    }

    private func publish(now: Double) {
        var text = ""
        switch tracker.state {
        case .unknown:
            text = ""
        case .staying(let id, let since):
            let length = Self.duration(now - since)
            if let id, let p = book.places.first(where: { $0.id == id }) {
                text = "\(book.symbol(p)) \(book.label(p)) · \(length)"
            } else {
                text = "📍 here · \(length)"
            }
        case .moving(_, let from, let towards, let distance, let speed):
            let mode = Geo.mode(speed)
            if let towards, let p = book.places.first(where: { $0.id == towards }), let distance {
                text = "\(mode) → \(book.label(p)) \(Geo.text(distance))"
            } else if let from, let p = book.places.first(where: { $0.id == from }), let f = lastFix {
                text = "\(mode) \(Geo.text(Geo.distance(f.lat, f.lon, p.lat, p.lon))) from \(book.label(p))"
            } else {
                text = "\(mode) on the way"
            }
        }
        if text != status { status = text }
    }

    private func save() {
        UserDefaults.standard.set(book.data, forKey: PlaceBook.key)
        lastSave = Date()
    }

    /// the learned places to the iPhone (its Places page)
    private func send() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        WCSession.default.sendMessage([PlaceBook.key: book.data], replyHandler: nil, errorHandler: nil)
        lastSend = Date()
    }

    static func duration(_ s: Double) -> String {
        let m = Int(max(0, s) / 60)
        return m >= 60 ? "\(m / 60) h \(String(format: "%02d", m % 60))" : "\(m) min"
    }

    static func clock(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(date: .omitted, time: .shortened) }
}
