#if FLOW_METER
import SwiftUI
import WatchKit

/// Only in the test build: a small orange sign at the top, and behind it the numbers and the battery comparison.
/// Nothing leaves the watch.
struct TestSign: ViewModifier {
    @ObservedObject private var log = TestLog.shared
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var phase
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .overlay { if log.onGraphicsChip && !dimmed { FlowGPUFace() } }
            .overlay(alignment: .top) {
                TimelineView(.everyMinute) { minute in
                    Text(dimmed ? "TEST" : log.line)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .background(Capsule().fill(Color.orange))
                        .fixedSize()
                        .onTapGesture { open = true }
                        .onChange(of: minute.date) { _, _ in log.note(dimmed: dimmed) }
                }
                .padding(.top, 2)
            }
            .ignoresSafeArea()
            .sheet(isPresented: $open) { TestPage(close: { open = false }) }
            .onAppear { log.note(dimmed: dimmed) }
            .onChange(of: dimmed) { _, now in log.note(dimmed: now) }
            .onChange(of: phase) { _, now in log.watch(now == .active) }
            .onChange(of: log.quickDone) { _, _ in open = true }
    }
}

struct TestRun: Codable, Identifiable {
    enum Kind: String, Codable { case sage = "Sage Flow", still = "Sage Flow, light frozen", apple = "Apple's Flow" }

    var id = UUID()
    var kind: Kind
    var began = Date()
    var ended: Date?
    var batteryBefore: Float
    var batteryAfter: Float?
    var awake = FlowMeter.Reading()
    var dimmed = FlowMeter.Reading()

    var hours: Double { (ended ?? Date()).timeIntervalSince(began) / 3600 }
}

@MainActor
final class TestLog: ObservableObject {
    static let shared = TestLog()

    @Published private(set) var line = "TEST"
    @Published private(set) var runs: [TestRun] = []
    @Published private(set) var awake = FlowMeter.Reading()
    @Published private(set) var dimmed = FlowMeter.Reading()
    /// the picture comes from the graphics chip (experiment)
    @Published private(set) var onGraphicsChip = UserDefaults.standard.bool(forKey: "flow.gpu")
    /// the short test: the face as it is, then frozen, then drawn by the graphics chip
    @Published private(set) var quick: [FlowMeter.Reading] = []
    @Published private(set) var quickDone = 0

    private var last = FlowMeter.shared.read()
    private var wasDimmed = false
    private var timer: Timer?
    private var recent: [FlowMeter.Reading] = []
    private var phase: Int?
    private var settle = 0
    private let file = URL.documentsDirectory.appending(path: "flow-test.json")

    private init() {
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        if let d = try? Data(contentsOf: file), let r = try? JSONDecoder().decode([TestRun].self, from: d) { runs = r }
        apply(runs.last.flatMap { $0.ended == nil ? $0.kind : nil })
    }

    var battery: Float { WKInterfaceDevice.current().batteryLevel * 100 }
    var running: TestRun? { runs.last.flatMap { $0.ended == nil ? $0 : nil } }

    /// everything since the last note belongs to the state the watch was in until now
    func note(dimmed now: Bool) {
        let r = FlowMeter.shared.read(), d = r - last
        last = r
        if wasDimmed { dimmed = dimmed + d } else { awake = awake + d }
        if let i = runs.indices.last, runs[i].ended == nil {
            if wasDimmed { runs[i].dimmed = runs[i].dimmed + d } else { runs[i].awake = runs[i].awake + d }
            if now != wasDimmed || wasDimmed { save() }
        }
        if !wasDimmed && !now { quickStep(d) }
        wasDimmed = now
        watch(!now)
        recent.append(d)
        if recent.count > 5 { recent.removeFirst() }
        if !now {
            let s = recent.reduce(FlowMeter.Reading(), +)
            line = String(format: "TEST %.0f %% · %.0f fps", 100 * s.processor / max(s.clock, 0.1), s.frames / max(s.clock, 0.1))
        }
    }

    /// once a second, only while the screen is awake
    func watch(_ on: Bool) {
        if !on {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            recent = []
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { TestLog.shared.note(dimmed: false) }
            }
        }
    }

    // MARK: one-minute test

    func startQuick() {
        quick = Array(repeating: FlowMeter.Reading(), count: 3)
        begin(0)
    }

    private func quickStep(_ d: FlowMeter.Reading) {
        guard let p = phase else { return }
        if settle > 0 {
            settle -= 1
            return
        }
        quick[p] = quick[p] + d
        guard quick[p].clock >= 20 else { return }
        begin(p < 2 ? p + 1 : nil)
        if phase == nil { quickDone += 1 }
    }

    private func begin(_ p: Int?) {
        phase = p
        settle = 5
        FlowMeter.shared.frozen = p == 1 || p == 2
        onGraphicsChip = p == 2
    }

    // MARK: battery comparison

    func start(_ kind: TestRun.Kind) {
        stop()
        runs.append(TestRun(kind: kind, batteryBefore: battery))
        apply(kind)
        save()
    }

    func stop() {
        guard let i = runs.indices.last, runs[i].ended == nil else { return }
        runs[i].ended = Date()
        runs[i].batteryAfter = battery
        apply(nil)
        save()
    }

    func clear() {
        runs = []
        apply(nil)
        save()
    }

    private func apply(_ kind: TestRun.Kind?) {
        FlowMeter.shared.frozen = kind == .still || onGraphicsChip
        FlowMeter.shared.withoutWorkout = kind == .apple
        if kind == .apple { FlowSession.shared.endForTest() } else { FlowSession.shared.start() }
    }

    private func save() { try? JSONEncoder().encode(runs).write(to: file) }
}

private struct TestPage: View {
    let close: () -> Void
    @ObservedObject private var log = TestLog.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                title("Short test (75 s)")
                if log.quick.count == 3, log.quickDone > 0 {
                    values("Face as it is", log.quick[0])
                    values("Light frozen", log.quick[1])
                    values("Drawn by the graphics chip (try-out)", log.quick[2])
                }
                Button("Start (keep the screen on)") {
                    log.startQuick()
                    close()
                }
                title("Battery comparison")
                if let r = log.running {
                    result(r)
                    Button("Stop") { log.stop() }
                } else {
                    Button("Sage Flow") { log.start(.sage) }
                    Button("Apple's Flow") { log.start(.apple) }
                    Button("Light frozen") { log.start(.still) }
                }
                ForEach(log.runs.filter { $0.ended != nil }.reversed()) { result($0) }
                title("Since the start")
                values("Awake", log.awake)
                values("Always-on", log.dimmed)
                if !log.runs.isEmpty { Button("Delete all runs", role: .destructive) { log.clear() } }
            }
            .font(.system(size: 13))
        }
    }

    private func title(_ s: String) -> some View { Text(s).font(.system(size: 15, weight: .bold)).foregroundStyle(.orange) }

    private func values(_ name: String, _ r: FlowMeter.Reading) -> some View {
        let s = max(r.clock, 0.001), n = max(r.frames, 1)
        var lines = [String(format: "%@ (%.0f s)", name, r.clock), String(format: "Processor %.1f %%", 100 * r.processor / s)]
        if r.energy > 0 { lines.append(String(format: "App %.1f mW", 1000 * r.energy / s)) }
        lines.append(String(format: "%.1f fps, %.0f wake-ups/s", r.frames / s, r.wakeups / s))
        if r.frames > 0 { lines.append(String(format: "Light %.1f ms, picture %.1f ms", 1000 * r.light / n, 1000 * r.picture / n)) }
        lines.append(String(format: "Memory %.0f MB", r.memory))
        return Text(lines.joined(separator: "\n"))
    }

    private func result(_ r: TestRun) -> some View {
        let used = r.batteryBefore - (r.batteryAfter ?? log.battery)
        var lines = [r.kind.rawValue, String(format: "%.0f %% in %.1f h = %.1f %% per hour", used, r.hours, Double(used) / max(r.hours, 0.01))]
        if r.kind != .apple { lines.append(String(format: "Awake %.0f min, processor %.0f s", r.awake.clock / 60, r.awake.processor + r.dimmed.processor)) }
        if r.kind == .apple && r.ended == nil { lines.append("Now press the crown and use Apple's Flow. Come back here to stop.") }
        return Text(lines.joined(separator: "\n"))
    }
}
#endif
