#if targetEnvironment(simulator)
import SwiftUI

/// Only in the simulator, for `testMovesWithoutHitches`: how long the longest pause between two pictures is while "Bearbeiten"
/// or the light mode opens, and in how many steps the colour moves while the crown turns, until it rests. Switched on with "-flow.smooth YES".
@MainActor
final class FlowSmooth: ObservableObject {
    static let shared = FlowSmooth()
    let on = UserDefaults.standard.bool(forKey: "flow.smooth")
    /// one line for each thing that was measured
    @Published private(set) var lines: [String] = []

    private var last: Double?
    /// the pauses of the last two seconds
    private var recent: [(at: Double, pause: Double)] = []
    private var measuring: (name: String, end: Double, quiet: Double)?
    private var longest = 0.0
    private var place = 0.0
    private var places: [Double] = []

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    func opened(at position: Double) {
        place = position
        begin("opening")
    }

    func light() { begin("light mode") }

    func turned(to position: Double) {
        let step = abs(position - place)
        if measuring == nil, step > 0.01 {
            begin("turning")
        } else if step > 0.001, let m = measuring, m.name == "turning" {
            // coming to rest on a colour still belongs to the turn
            measuring?.end = max(m.end, Self.now + 0.8)
        }
        place = position
    }

    /// the crown moved the list before anybody listened
    func unheard(_ now: Double, _ start: Double) {
        if on { lines.append(String(format: "not listening yet: list at %.2f, colour %.2f", now, start)) }
    }

    /// the crown rests in the light mode: so many steps since it opened, and how bright that is
    func crown(_ steps: Double, _ level: Double) {
        if on { lines.append(String(format: "crown rests at %.2f steps, %.0f %%", steps, 100 * level)) }
    }

    private func begin(_ name: String) {
        guard on else { return }
        measuring = (name, Self.now + 1.5, recent.map { $0.pause }.max() ?? 0)
        longest = 0
        places = [place]
    }

    /// a new picture is on the screen
    func picture() {
        guard on else { return }
        let t = Self.now, pause = last.map { t - $0 } ?? 0
        last = t
        recent.append((t, pause))
        recent.removeAll { $0.at < t - 2 }
        guard let m = measuring else { return }
        longest = max(longest, pause)
        places.append(place)
        guard t > m.end else { return }
        measuring = nil
        let steps = zip(places.dropFirst(), places).map { abs($0 - $1) }
        lines.append(String(format: "%@: longest pause %.0f ms, before %.0f ms, colour in %d steps, the largest %.2f",
                            m.name, 1000 * longest, 1000 * m.quiet, steps.filter { $0 > 0.001 }.count, steps.max() ?? 0))
    }
}

/// the lines, where the test can read them
struct FlowSmoothText: View {
    @ObservedObject private var smooth = FlowSmooth.shared

    var body: some View {
        if smooth.on {
            Text(smooth.lines.joined(separator: "\n"))
                .font(.system(size: 4))
                .accessibilityIdentifier("smooth")
                .allowsHitTesting(false)
        }
    }
}
#endif
