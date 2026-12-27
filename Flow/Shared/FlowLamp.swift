import Foundation

// The user's own lamp, and only that one: what it can show, what it is told, what can go wrong. Nothing here talks to anybody.

/// White with a warmth, or a colour.
enum LampTint: Hashable, Codable {
    /// kelvin
    case white(Int)
    /// degrees, percent
    case colour(hue: Int, saturation: Int)

    /// red, green, blue at full brightness (0...255); the brightness is told on its own
    var rgb: (red: Int, green: Int, blue: Int)? {
        guard case let .colour(hue, saturation) = self else { return nil }
        let h = Double((hue % 360 + 360) % 360) / 60, s = Double(min(100, max(0, saturation))) / 100
        func part(_ n: Double) -> Int {
            let k = (n + h).truncatingRemainder(dividingBy: 6)
            return Int((255 * (1 - s * max(0, min(k, 4 - k, 1)))).rounded())
        }
        return (part(5), part(3), part(1))
    }

    /// nil if there is no light in it
    init?(red: Int, green: Int, blue: Int) {
        let top = max(red, green, blue), span = Double(top - min(red, green, blue))
        guard top > 0 else { return nil }
        var h = 0.0
        if span > 0 {
            if top == red {
                h = Double(green - blue) / span
            } else if top == green {
                h = Double(blue - red) / span + 2
            } else {
                h = Double(red - green) / span + 4
            }
        }
        self = .colour(hue: (Int((h * 60).rounded()) + 360) % 360, saturation: Int((100 * span / Double(top)).rounded()))
    }
}

/// nil: unknown
struct LampState: Codable, Equatable {
    var on: Bool?
    /// percent
    var level: Int?
    var tint: LampTint?

    /// what is unknown here comes from there
    func filled(from s: LampState) -> LampState { LampState(on: on ?? s.on, level: level ?? s.level, tint: tint ?? s.tint) }
}

/// what this lamp can do
struct LampSkills: Codable, Equatable {
    var level = false
    /// from warm to cold, kelvin; nil: no choice of white
    var white: ClosedRange<Int>?
    var colour = false
    /// nil: any of them; otherwise only these
    var only: [LampTint]?

    func can(_ tint: LampTint) -> Bool {
        if let only, !only.contains(tint) { return false }
        if case .white = tint { return white != nil }
        return colour
    }
}

/// what comes back from the lamp
struct LampReport: Equatable {
    var state = LampState()
    /// nil: not told this time
    var skills: LampSkills?
    var presets: [LampPreset]?
    /// the lamp itself has said it; otherwise somebody only promised to tell it
    var proven = true
}

/// Always a fixed state, never "the other way round": it may arrive twice and nothing goes wrong.
struct LampCommand: Equatable {
    static let levels = 10...100, kelvins = 2200...6500

    let on: Bool
    /// nil: stays as it is
    let level: Int?
    let tint: LampTint?
    /// the lamp is on already: only the colour has to be told
    let colourOnly: Bool

    init(on: Bool, level: Int? = nil, tint: LampTint? = nil, colourOnly: Bool = false) {
        self.on = on
        self.level = on ? level.map { min(Self.levels.upperBound, max(Self.levels.lowerBound, $0)) } : nil
        switch tint {
        case let .white(k)? where on: self.tint = .white(min(Self.kelvins.upperBound, max(Self.kelvins.lowerBound, k)))
        case let .colour(h, s)? where on: self.tint = .colour(hue: (h % 360 + 360) % 360, saturation: min(100, max(0, s)))
        default: self.tint = nil
        }
        self.colourOnly = colourOnly && on && level == nil && tint != nil
    }

    /// both in one: the newer one counts, what it leaves open comes from this one
    func followed(by next: LampCommand) -> LampCommand {
        guard on, next.on else { return next }
        return LampCommand(on: true, level: next.level ?? level, tint: next.tint ?? tint, colourOnly: colourOnly && next.colourOnly)
    }

    func applied(to s: LampState) -> LampState { LampState(on: on, level: level ?? s.level, tint: tint ?? s.tint) }
}

enum LampFault: String, Error {
    /// the iPhone is off or too far away
    case noPhone
    /// the iPhone is not in the Wi-Fi
    case noNetwork
    /// the user has not allowed Sage Flow on the iPhone to use the home network
    case notAllowed
    case noAnswer
    /// the user has not said yet that this is their lamp, or another one has got its address
    case notMine
    /// the switch on the internet is not set up
    case noSwitch
    case noInternet, wrongKey, tooMany
    /// refused because it came too late
    case late
    /// the switch says that it could not pass it on
    case notPassed

    init(_ error: Error) { self = error as? LampFault ?? .noAnswer }

    /// nobody has said no: the lamp may have done it all the same
    var unsure: Bool { self == .noAnswer || self == .noInternet }

    var text: String {
        switch self {
        case .noPhone: return "iPhone nicht erreichbar"
        case .noNetwork: return "iPhone nicht im WLAN"
        case .notAllowed: return "Am iPhone lokales Netzwerk erlauben"
        case .noAnswer, .notPassed: return "Lampe antwortet nicht"
        case .notMine: return "Lampe am iPhone bestätigen"
        case .noSwitch: return "Licht am iPhone einrichten"
        case .noInternet: return "Kein Internet"
        case .wrongKey: return "Licht am iPhone neu einrichten"
        case .tooMany: return "Zu schnell, kurz warten"
        case .late: return "Bitte nochmal"
        }
    }
}

/// one of the few lights to choose from; the user picks them on the iPhone
struct LampPreset: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var tint: LampTint
    /// nil: the brightness stays as it is
    var level: Int?

    /// Everything there is to pick from, in the order of the switch on the internet, number one first: Google Home has one
    /// rule for each of them, so there is nothing in between.
    static let all = [white("Kerzenlicht", 2200), white("Warmweiß", 2700), white("Neutralweiß", 4000), white("Tageslicht", 5000), white("Kaltweiß", 6500),
                      colour("Abendrot", 0xFF6638), colour("Rot", 0xFF0000), colour("Orange", 0xFF7A00), colour("Gelb", 0xFFC800), colour("Grün", 0x00FF3C),
                      colour("Türkis", 0x00FFC8), colour("Tiefblau", 0x0000FF), colour("Blau", 0x3A8DFF), colour("Violett", 0xA65CFF), colour("Pink", 0xFF28A0)]
        .enumerated().map { i, p in
            // always the same ids, so that the watch does not take them for new ones
            LampPreset(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(i + 1))), name: p.name, tint: p.tint)
        }
    static let start = ["Kerzenlicht", "Warmweiß", "Tageslicht", "Kaltweiß", "Blau"].compactMap { name in all.first { $0.name == name } }
    /// so many fit in the row on the watch
    static let number = 3...5

    private static func white(_ name: String, _ kelvin: Int) -> (name: String, tint: LampTint) { (name, .white(kelvin)) }
    private static func colour(_ name: String, _ c: Int) -> (name: String, tint: LampTint) {
        (name, LampTint(red: c >> 16, green: c >> 8 & 255, blue: c & 255) ?? .white(2700))
    }
}

/// What stays on this device. The iPhone keeps the presets and which lamp it is, the watch what it was told last.
struct LampMemory {
    var store = UserDefaults.standard

    var presets: [LampPreset] {
        get { read("lamp.presets") ?? LampPreset.start }
        nonmutating set { write(newValue, "lamp.presets") }
    }
    /// nil: the lamp has never told
    var skills: LampSkills? {
        get { read("lamp.skills") }
        nonmutating set { write(newValue, "lamp.skills") }
    }
    /// how bright the lamp was and which colour it had
    var last: LampState {
        get { read("lamp.last") ?? LampState() }
        nonmutating set { write(newValue, "lamp.last") }
    }

    func read<T: Decodable>(_ key: String) -> T? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    func write<T: Encodable>(_ value: T, _ key: String) { store.set(try? JSONEncoder().encode(value), forKey: key) }
}

/// Between watch and iPhone: plain dictionaries, as the system wants them.
enum LampLink {
    static let ask = "lamp", read = "read", set = "set"
    /// the watch does not have the key to the switch yet; the iPhone hands it over with its answer, or by itself after the scan
    static let needsKey = "needsKey", key = "key"
    /// the lights to pick from, whenever they change
    static let presets = "presets"
    /// seconds since 1970; the iPhone tells the lamp nothing later than this
    static let until = "until"
    /// the iPhone stops so much earlier, so that nothing is switched after the watch has given up
    static let margin = 0.5

    static func pack(_ c: LampCommand) -> [String: Any] { pack(LampState(on: c.on, level: c.level, tint: c.tint)) }

    static func command(_ d: [String: Any]) -> LampCommand? {
        let s = state(d)
        return s.on.map { LampCommand(on: $0, level: s.level, tint: s.tint) }
    }

    static func pack(_ r: LampReport) -> [String: Any] {
        var d = pack(r.state)
        if let s = r.skills { d["skills"] = try? JSONEncoder().encode(s) }
        if let p = r.presets { d["presets"] = try? JSONEncoder().encode(p) }
        return d
    }

    static func pack(_ f: LampFault) -> [String: Any] { ["fault": f.rawValue] }

    static func report(_ d: [String: Any]) throws -> LampReport {
        if let f = d["fault"] as? String { throw LampFault(rawValue: f) ?? .noAnswer }
        let s = state(d)
        guard s.on != nil else { throw LampFault.noAnswer }
        return LampReport(state: s, skills: (d["skills"] as? Data).flatMap { try? JSONDecoder().decode(LampSkills.self, from: $0) },
                          presets: (d["presets"] as? Data).flatMap { try? JSONDecoder().decode([LampPreset].self, from: $0) })
    }

    private static func pack(_ s: LampState) -> [String: Any] {
        var d: [String: Any] = [:]
        if let on = s.on { d["on"] = on }
        if let level = s.level { d["level"] = level }
        switch s.tint {
        case let .white(k)?: d["kelvin"] = k
        case let .colour(h, s)?:
            d["hue"] = h
            d["saturation"] = s
        case nil: break
        }
        return d
    }

    private static func state(_ d: [String: Any]) -> LampState {
        var s = LampState(on: d["on"] as? Bool, level: d["level"] as? Int)
        if let k = d["kelvin"] as? Int { s.tint = .white(k) }
        if let h = d["hue"] as? Int, let p = d["saturation"] as? Int { s.tint = .colour(hue: h, saturation: p) }
        return s
    }
}
