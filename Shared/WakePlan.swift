import Foundation

/// Every night: wake after `cycles` sleep cycles, counted from the moment you fall asleep, and at `latest` at the
/// latest. Inside the `window` before that, the watch wakes you at the first light moment (the end of a cycle:
/// stirring, or the heart rate rising); the lamp brightens over `sunrise` minutes, from warm and dim to bright,
/// reaching full at the planned wake.
///
/// Set on the iPhone (Lamps › Wake up), sent to the watch in the application context.
struct WakePlan: Codable, Equatable {
    var enabled = true
    /// sleep cycles to sleep
    var cycles = 4
    /// one cycle's length in minutes; nil: learned from Apple's stages of the last nights (else 90)
    var cycleMinutes: Double? = nil
    /// the latest wake, minutes after midnight (390 = 06:30)
    var latest = 390.0
    /// minutes before the planned wake in which a light moment wakes you
    var window = 30.0
    /// minutes the lamp takes to reach full brightness, ending at the planned wake
    var sunrise = 30.0
    /// the watch starts looking for sleep from this time, minutes after midnight (1200 = 20:00)
    var armFrom = 1200.0
    /// vibrate (off: only the light wakes you)
    var vibrate = true
    /// the vibration stops by itself after this many minutes
    var ringMinutes = 5.0
    /// the vibration (AlarmPattern id)
    var pattern = AlarmPattern.standard.id
    /// naps: during the day the watch notices when you fall asleep and wakes you after one cycle
    var naps = true
    /// a nap is looked for from this time (minutes after midnight, 09:00) until `armFrom`
    var napFrom = 540.0
    /// the nap's wake window, minutes after falling asleep (from main: 70-100)
    var napEarliest = 70.0
    var napLatest = 100.0
    /// the lamp goes on (full) when a nap alarm goes off
    var napLight = false

    static let key = "wakePlan"
    static let defaultCycle = 90.0
    static let cycleRange = 70.0...130.0
    /// the lamp's range during the sunrise
    static let levels = (from: 10, to: 100)
    static let kelvins = (from: 2200, to: 4200)

    init() {}

    /// older saved plans lack newer fields: those take their defaults
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WakePlan()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        cycles = try c.decodeIfPresent(Int.self, forKey: .cycles) ?? d.cycles
        cycleMinutes = try c.decodeIfPresent(Double.self, forKey: .cycleMinutes)
        latest = try c.decodeIfPresent(Double.self, forKey: .latest) ?? d.latest
        window = try c.decodeIfPresent(Double.self, forKey: .window) ?? d.window
        sunrise = try c.decodeIfPresent(Double.self, forKey: .sunrise) ?? d.sunrise
        armFrom = try c.decodeIfPresent(Double.self, forKey: .armFrom) ?? d.armFrom
        vibrate = try c.decodeIfPresent(Bool.self, forKey: .vibrate) ?? d.vibrate
        ringMinutes = try c.decodeIfPresent(Double.self, forKey: .ringMinutes) ?? d.ringMinutes
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? d.pattern
        naps = try c.decodeIfPresent(Bool.self, forKey: .naps) ?? d.naps
        napFrom = try c.decodeIfPresent(Double.self, forKey: .napFrom) ?? d.napFrom
        napEarliest = try c.decodeIfPresent(Double.self, forKey: .napEarliest) ?? d.napEarliest
        napLatest = try c.decodeIfPresent(Double.self, forKey: .napLatest) ?? d.napLatest
        napLight = try c.decodeIfPresent(Bool.self, forKey: .napLight) ?? d.napLight
    }

    /// whether a nap is looked for at `now` (between `napFrom` and `armFrom`)
    func napTime(_ now: Date, calendar: Calendar = .current) -> Bool {
        guard naps else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let m = Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
        return m >= napFrom && m < armFrom
    }

    /// a nap's wake window after falling asleep at `onset`
    func napWindow(onset: Date) -> (opens: Date, closes: Date) {
        let latest = max(napLatest, napEarliest + 10)
        return (onset.addingTimeInterval(napEarliest * 60), onset.addingTimeInterval(latest * 60))
    }

    static func decode(_ data: Data?) -> WakePlan? { data.flatMap { try? JSONDecoder().decode(WakePlan.self, from: $0) } }
    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    static var saved: WakePlan {
        get { decode(UserDefaults.standard.data(forKey: key)) ?? WakePlan() }
        set { UserDefaults.standard.set(newValue.data, forKey: key) }
    }

    /// the night `now` belongs to: watched from `armFrom` until the latest wake (the next `latest` at or after now)
    func night(at now: Date, calendar: Calendar = .current) -> (arm: Date, latest: Date) {
        let day = calendar.startOfDay(for: now)
        var latestDate = day.addingTimeInterval(latest * 60)
        if latestDate < now { latestDate = calendar.date(byAdding: .day, value: 1, to: latestDate) ?? latestDate.addingTimeInterval(86_400) }
        let before = (latest - armFrom + 1440).truncatingRemainder(dividingBy: 1440)
        return (latestDate.addingTimeInterval(-before * 60), latestDate)
    }

    /// when to wake: `cycles` cycles after falling asleep, never after `latest`; the light-moment window before it.
    /// Without a moment of falling asleep, the latest wake.
    func wake(onset: Date?, latest: Date, cycle: Double) -> (opens: Date, closes: Date) {
        var closes = latest
        if let onset { closes = min(onset.addingTimeInterval(Double(cycles) * cycle * 60), latest) }
        var opens = closes.addingTimeInterval(-window * 60)
        if let onset, opens < onset { opens = onset }
        return (opens, closes)
    }

    /// the lamp during the sunrise that ends at `closes` (nil: outside it). Brightness climbs slowly first
    /// (quadratic), the colour from warm to neutral.
    func light(at t: Date, closes: Date) -> (level: Int, kelvin: Int)? {
        let length = sunrise * 60
        guard length > 0 else { return nil }
        let start = closes.addingTimeInterval(-length)
        guard t >= start, t <= closes else { return nil }
        let p = min(1, max(0, t.timeIntervalSince(start) / length))
        let level = Double(Self.levels.from) + Double(Self.levels.to - Self.levels.from) * p * p
        let kelvin = Double(Self.kelvins.from) + Double(Self.kelvins.to - Self.kelvins.from) * p
        return (Int(level.rounded()), Int((kelvin / 100).rounded() * 100))
    }

    /// The typical cycle length (minutes) in Apple's stages of several nights: a cycle ends with a REM period (REM
    /// bouts less than 20 min apart are one period, at least 3 min of REM); the first starts when you fall asleep.
    /// The median of the complete cycles, in `cycleRange`; nil with fewer than 3.
    static func cycleMinutes(stages: [(start: Double, end: Double, stage: String)]) -> Double? {
        let sorted = stages.sorted { $0.start < $1.start }
        var nights: [[(start: Double, end: Double, stage: String)]] = []
        for s in sorted {
            if let last = nights.last?.last, s.start - last.end < 3 * 3600 { nights[nights.count - 1].append(s) } else { nights.append([s]) }
        }
        var lengths: [Double] = []
        for n in nights {
            guard let onset = n.first(where: { $0.stage != "awake" && $0.stage != "inbed" })?.start else { continue }
            var periods: [(start: Double, end: Double, rem: Double)] = []
            for s in n where s.stage == "rem" {
                if let p = periods.last, s.start - p.end < 20 * 60 {
                    periods[periods.count - 1].end = s.end
                    periods[periods.count - 1].rem += s.end - s.start
                } else {
                    periods.append((s.start, s.end, s.end - s.start))
                }
            }
            var from = onset
            for p in periods where p.rem >= 180 {
                lengths.append((p.end - from) / 60)
                from = p.end
            }
        }
        guard lengths.count >= 3 else { return nil }
        let m = SleepParams.median(lengths)
        return min(max(m, cycleRange.lowerBound), cycleRange.upperBound)
    }
}

/// iPhone -> watch messages for the wake-up
enum WakeLink {
    /// [testKey: seconds]: the morning in a minute (sunrise, then the alarm)
    static let testKey = "wakeTest"
    /// [stopKey: true]: stop the alarm
    static let stopKey = "wakeStop"
    /// [previewKey: pattern id]: play that vibration for 12 s (its whole climb, sped up)
    static let previewKey = "wakePreview"
}
