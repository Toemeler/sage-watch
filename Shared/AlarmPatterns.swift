import Foundation

/// The wake-up vibrations to choose from (iPhone › Wake up › Vibration). Taps only, no ringtone. (The watch adds
/// its own faint tick to some taps unless it is in Silent mode; with Silent mode on, only the vibration is left.)
///
/// A pattern is a list of phases, each from the start of the alarm until `until` seconds: a burst of taps every
/// `gap` seconds (± `jitter` share, for the irregular ones). Most start soft and grow stronger.
struct AlarmPattern: Identifiable, Equatable {
    /// the taps the watch can play (mapped to WKHapticType on the watch)
    enum Tap: String, CaseIterable {
        case click, up, down, start, stop, retry, success, failure, notification, left, right
    }

    struct Phase: Equatable {
        var until: Double
        var gap: Double
        var taps: [Double: Tap]          // offset in the burst (s) -> tap
        var jitter = 0.0
    }

    let id: String
    let name: String
    let note: String
    let phases: [Phase]

    /// the phase at `t` seconds into the alarm
    func phase(at t: Double) -> Phase {
        phases.first { t < $0.until } ?? phases[phases.count - 1]
    }

    private static func burst(_ taps: [(Double, Tap)]) -> [Double: Tap] { Dictionary(uniqueKeysWithValues: taps) }
    private static func one(_ t: Tap) -> [Double: Tap] { [0: t] }

    static let all: [AlarmPattern] = [
        AlarmPattern(id: "gentle", name: "Gentle rise", note: "soft clicks, then taps, then knocks over 2 minutes", phases: [
            Phase(until: 30, gap: 2.5, taps: one(.click)),
            Phase(until: 60, gap: 2.5, taps: one(.up)),
            Phase(until: 120, gap: 2.5, taps: one(.start)),
            Phase(until: .infinity, gap: 2.5, taps: one(.notification)),
        ]),
        AlarmPattern(id: "heartbeat", name: "Heartbeat", note: "a double beat like a resting heart, slowly stronger", phases: [
            Phase(until: 40, gap: 1.6, taps: burst([(0, .click), (0.28, .click)])),
            Phase(until: 90, gap: 1.3, taps: burst([(0, .up), (0.28, .click)])),
            Phase(until: .infinity, gap: 1.1, taps: burst([(0, .start), (0.28, .up)])),
        ]),
        AlarmPattern(id: "waves", name: "Waves", note: "up and down, like breathing", phases: [
            Phase(until: 60, gap: 4, taps: burst([(0, .up), (1.8, .down)])),
            Phase(until: .infinity, gap: 3, taps: burst([(0, .up), (1.4, .down)])),
        ]),
        AlarmPattern(id: "rain", name: "Raindrops", note: "irregular soft drops, more and more of them", phases: [
            Phase(until: 30, gap: 3, taps: one(.click), jitter: 0.6),
            Phase(until: 70, gap: 1.6, taps: one(.click), jitter: 0.6),
            Phase(until: 120, gap: 0.9, taps: one(.up), jitter: 0.6),
            Phase(until: .infinity, gap: 0.6, taps: one(.start), jitter: 0.5),
        ]),
        AlarmPattern(id: "knock", name: "Knock knock", note: "two knocks and a pause", phases: [
            Phase(until: 60, gap: 3, taps: burst([(0, .click), (0.35, .click)])),
            Phase(until: .infinity, gap: 2.5, taps: burst([(0, .start), (0.35, .start)])),
        ]),
        AlarmPattern(id: "stairs", name: "Staircase", note: "1, 2, 3, then 4 taps per step", phases: [
            Phase(until: 20, gap: 3, taps: one(.up)),
            Phase(until: 40, gap: 3, taps: burst([(0, .up), (0.3, .up)])),
            Phase(until: 60, gap: 3, taps: burst([(0, .up), (0.3, .up), (0.6, .up)])),
            Phase(until: .infinity, gap: 3, taps: burst([(0, .start), (0.3, .start), (0.6, .start), (0.9, .start)])),
        ]),
        AlarmPattern(id: "sunrise", name: "Slow dawn", note: "very slow at first: a tap every 6 s, then faster", phases: [
            Phase(until: 60, gap: 6, taps: one(.click)),
            Phase(until: 120, gap: 3, taps: one(.up)),
            Phase(until: 180, gap: 1.5, taps: one(.start)),
            Phase(until: .infinity, gap: 1.5, taps: one(.notification)),
        ]),
        AlarmPattern(id: "pulse", name: "Pulse", note: "an even pulse every 1.5 s", phases: [
            Phase(until: .infinity, gap: 1.5, taps: one(.retry)),
        ]),
        AlarmPattern(id: "drum", name: "Drumroll", note: "a quick roll of clicks, then a pause", phases: [
            Phase(until: 60, gap: 4, taps: burst([(0, .click), (0.12, .click), (0.24, .click), (0.36, .click), (0.48, .click), (0.6, .up)])),
            Phase(until: .infinity, gap: 3, taps: burst([(0, .click), (0.12, .click), (0.24, .click), (0.36, .click), (0.48, .click), (0.6, .start)])),
        ]),
        AlarmPattern(id: "turns", name: "Left, right", note: "the navigation taps, left then right", phases: [
            Phase(until: .infinity, gap: 3, taps: burst([(0, .left), (1.2, .right)])),
        ]),
        AlarmPattern(id: "chime", name: "Good morning", note: "the cheerful success tap every 3 s", phases: [
            Phase(until: .infinity, gap: 3, taps: one(.success)),
        ]),
        AlarmPattern(id: "insistent", name: "Insistent", note: "strong from the first second, every 2 s", phases: [
            Phase(until: .infinity, gap: 2, taps: burst([(0, .notification), (0.5, .failure)])),
        ]),
    ]

    static let standard = all[0]

    static func named(_ id: String?) -> AlarmPattern { all.first { $0.id == id } ?? standard }
}
