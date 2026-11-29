import Foundation

/// Where you are: the watch learns your places from where you stay, by itself.
///
/// A stay: 10 minutes within about 150 m. Each stay belongs to a place (a new one, or a known one within 200 m), and
/// every minute there is counted by hour of the day. Home is the place of your nights (most time 00-06, at least
/// 2 h); Work the place, other than home, of your weekday daytime (most time Mon-Fri 08-18, at least 3 h on 2 days).
/// The others are "Place 2", "Place 3", ... until you name them on the iPhone.
struct Place: Codable, Identifiable, Equatable {
    var id: String
    var lat: Double
    var lon: Double
    /// your own name for it (from the iPhone)
    var name: String?
    /// seconds spent there, per hour of the day (0-23)
    var hours: [Double] = Array(repeating: 0, count: 24)
    /// seconds on weekdays between 08 and 18
    var weekdayDay: Double = 0
    /// the days (yyyy-MM-dd) with weekday daytime there
    var workDays: [String] = []
    var visits = 0
    var lastSeen: Double = 0
    /// fixes that went into the centre (it settles as more come)
    var fixes = 0

    var total: Double { hours.reduce(0, +) }
    var night: Double { hours[0..<6].reduce(0, +) }
}

struct PlaceBook: Codable, Equatable {
    var places: [Place] = []

    static let key = "placeBook"
    static let namesKey = "placeNames"     // iPhone -> watch: [id: name]

    static func decode(_ data: Data?) -> PlaceBook? { data.flatMap { try? JSONDecoder().decode(PlaceBook.self, from: $0) } }
    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    var home: Place? {
        places.filter { $0.night >= 2 * 3600 }.max { $0.night < $1.night }
    }

    var work: Place? {
        let h = home?.id
        return places.filter { $0.id != h && $0.weekdayDay >= 3 * 3600 && $0.workDays.count >= 2 }.max { $0.weekdayDay < $1.weekdayDay }
    }

    enum Kind: String { case home, work, other }

    func kind(_ p: Place) -> Kind {
        if p.id == home?.id { return .home }
        if p.id == work?.id { return .work }
        return .other
    }

    func label(_ p: Place) -> String {
        if let n = p.name, !n.isEmpty { return n }
        switch kind(p) {
        case .home: return "Home"
        case .work: return "Work"
        case .other:
            let others = places.filter { kind($0) == .other }.sorted { $0.id < $1.id }
            return "Place \((others.firstIndex { $0.id == p.id } ?? 0) + 2)"
        }
    }

    func symbol(_ p: Place) -> String {
        switch kind(p) {
        case .home: return "🏠"
        case .work: return "🏢"
        case .other: return "📍"
        }
    }

    /// the known place within `radius` m, nearest first
    func place(near lat: Double, _ lon: Double, radius: Double = 200) -> Place? {
        places.map { ($0, Geo.distance(lat, lon, $0.lat, $0.lon)) }.filter { $0.1 <= radius }.min { $0.1 < $1.1 }?.0
    }

    /// counts `seconds` at place `id` at time `t` (also settles its centre a little towards the fix)
    mutating func count(_ id: String, seconds: Double, at t: Date, lat: Double, lon: Double, calendar: Calendar = .current) {
        guard let i = places.firstIndex(where: { $0.id == id }) else { return }
        let c = calendar.dateComponents([.hour, .weekday, .year, .month, .day], from: t)
        let hour = c.hour ?? 0
        places[i].hours[hour] += seconds
        let weekday = c.weekday ?? 1                     // 1 Sunday ... 7 Saturday
        if (2...6).contains(weekday), (8..<18).contains(hour) {
            places[i].weekdayDay += seconds
            let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            if !places[i].workDays.contains(day) {
                places[i].workDays.append(day)
                if places[i].workDays.count > 30 { places[i].workDays.removeFirst() }
            }
        }
        places[i].lastSeen = t.timeIntervalSince1970
        let n = Double(min(places[i].fixes, 500) + 1)
        places[i].lat += (lat - places[i].lat) / n
        places[i].lon += (lon - places[i].lon) / n
        places[i].fixes += 1
    }

    /// a new place at this centre; returns its id
    mutating func add(lat: Double, lon: Double, at t: Date) -> String {
        let id = String(format: "%010.0f", t.timeIntervalSince1970)
        places.append(Place(id: id, lat: lat, lon: lon, lastSeen: t.timeIntervalSince1970, fixes: 1))
        return id
    }
}

/// Following you live: staying somewhere (and where), or on the way (and towards which known place).
struct PlaceTracker {
    static let stayRadius = 150.0          // m
    static let stayTime = 600.0            // s
    static let leaveRadius = 250.0         // m: further than this from the stay's centre ...
    static let leaveTime = 90.0            // ... for this long: you left
    static let maxAccuracy = 60.0          // m: worse fixes are ignored

    enum State: Equatable {
        case unknown
        /// at a place (nil id: a stay not yet a place), since
        case staying(place: String?, since: Double)
        /// on the way, since; `towards`: the known place you are getting closer to and its distance (m)
        case moving(since: Double, from: String?, towards: String?, distance: Double?, speed: Double)
    }

    enum Event: Equatable {
        case arrived(String, at: Double)
        case left(String, at: Double)
    }

    private(set) var state: State = .unknown
    private var anchor: (lat: Double, lon: Double, t: Double, n: Int)?
    private var outSince: Double?
    private var lastCount: Double?
    private var trail: [(t: Double, lat: Double, lon: Double)] = []
    private var stayCentre: (lat: Double, lon: Double)?

    init() {}

    /// one GPS fix; changes the book (learning) and returns arrivals and departures
    mutating func fix(t: Double, lat: Double, lon: Double, accuracy: Double, speed: Double, book: inout PlaceBook,
                      calendar: Calendar = .current) -> [Event] {
        guard accuracy >= 0, accuracy <= Self.maxAccuracy else { return [] }
        var events: [Event] = []
        trail.append((t, lat, lon))
        if let i = trail.firstIndex(where: { $0.t >= t - 600 }), i > 0 { trail.removeFirst(i) }

        switch state {
        case .staying(let id, _):
            guard let c = stayCentre else { break }
            if Geo.distance(lat, lon, c.lat, c.lon) > Self.leaveRadius {
                if outSince == nil { outSince = t }
                if let o = outSince, t - o >= Self.leaveTime {
                    if let id { events.append(.left(id, at: o)) }
                    state = .moving(since: o, from: id, towards: nil, distance: nil, speed: max(0, speed))
                    anchor = (lat, lon, t, 1)
                    outSince = nil
                    stayCentre = nil
                }
            } else {
                outSince = nil
                // count the time spent (every minute)
                if let id, let last = lastCount, t - last >= 60 {
                    book.count(id, seconds: t - last, at: Date(timeIntervalSince1970: t), lat: lat, lon: lon, calendar: calendar)
                    lastCount = t
                }
            }
        default:
            // look for a stay: every fix of the last 10 minutes close to their running centre
            if let a = anchor, Geo.distance(lat, lon, a.lat, a.lon) <= Self.stayRadius {
                let n = Double(a.n + 1)
                anchor = (a.lat + (lat - a.lat) / n, a.lon + (lon - a.lon) / n, a.t, a.n + 1)
            } else {
                anchor = (lat, lon, t, 1)
            }
            if let a = anchor, t - a.t >= Self.stayTime {
                var id = book.place(near: a.lat, a.lon)?.id
                if id == nil { id = book.add(lat: a.lat, lon: a.lon, at: Date(timeIntervalSince1970: t)) }
                if let id, let i = book.places.firstIndex(where: { $0.id == id }) { book.places[i].visits += 1 }
                book.count(id!, seconds: t - a.t, at: Date(timeIntervalSince1970: t), lat: a.lat, lon: a.lon, calendar: calendar)
                state = .staying(place: id, since: a.t)
                stayCentre = (a.lat, a.lon)
                lastCount = t
                events.append(.arrived(id!, at: a.t))
            } else if case .moving(let since, let from, _, _, _) = state {
                let towards = Self.approaching(trail: trail, book: book)
                state = .moving(since: since, from: from, towards: towards?.0, distance: towards?.1, speed: max(0, speed))
            } else if state == .unknown, trail.count > 1, let first = trail.first, Geo.distance(lat, lon, first.lat, first.lon) > Self.leaveRadius {
                state = .moving(since: t, from: nil, towards: nil, distance: nil, speed: max(0, speed))
            }
        }
        return events
    }

    /// the known place you have come at least 150 m closer to over the last few minutes (the one you approach
    /// fastest), with its distance now
    static func approaching(trail: [(t: Double, lat: Double, lon: Double)], book: PlaceBook) -> (String, Double)? {
        guard let now = trail.last, let then = trail.first(where: { $0.t >= now.t - 300 }), now.t - then.t >= 60 else { return nil }
        var best: (String, Double, Double)?
        for p in book.places {
            let a = Geo.distance(then.lat, then.lon, p.lat, p.lon)
            let b = Geo.distance(now.lat, now.lon, p.lat, p.lon)
            let gain = a - b
            if gain >= 150, best == nil || gain > best!.2 { best = (p.id, b, gain) }
        }
        return best.map { ($0.0, $0.1) }
    }
}

enum Geo {
    /// metres between two points (equirectangular: plenty for a few km)
    static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let k = 111_320.0
        let x = (lon2 - lon1) * k * cos((lat1 + lat2) / 2 * .pi / 180)
        let y = (lat2 - lat1) * k
        return (x * x + y * y).squareRoot()
    }

    /// "350 m", "1.2 km", "12 km"
    static func text(_ m: Double) -> String {
        if m < 950 { return "\(Int((m / 50).rounded() * 50)) m" }
        if m < 9950 { return String(format: "%.1f km", m / 1000) }
        return "\(Int((m / 1000).rounded())) km"
    }

    /// on foot, by bike, by car from the speed (m/s)
    static func mode(_ speed: Double) -> String {
        if speed < 0 { return "🚶" }
        if speed < 2.5 { return "🚶" }
        if speed < 7 { return "🚲" }
        return "🚗"
    }
}
