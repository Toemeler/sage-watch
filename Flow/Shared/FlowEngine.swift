import CoreGraphics
import Foundation

/// Runs the light and draws the face, 30 pictures a second. Everything happens on its own queue.
final class FlowEngine: @unchecked Sendable {
    /// called on the main thread
    var show: ((CGImage) -> Void)?

    private let queue = DispatchQueue(label: "flow.engine", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private let shapes = DispatchQueue(label: "flow.shapes", qos: .utility)
    private let light = FlowLight()
    private let renderer = FlowRenderer()
    private var timer: DispatchSourceTimer?
    private var look = FlowLook()
    private var wrist: (() -> V2)?
    private var wokeAt: Double?
    private var asleep = false
    private var warm = false
    private var clock: (second: Double, now: FlowTime, soon: FlowTime)?

    private struct Key: Hashable { var time: FlowTime; var style: FlowStyle }
    private let lock = NSLock()
    private var fields: [Key: FlowField] = [:]
    private var order: [Key] = []

    // MARK: from the main thread

    func set(look: FlowLook) { queue.async { self.look = look } }
    /// asked once per picture, on the queue of the engine: how the wrist pushes the light
    func set(wrist: (() -> V2)?) { queue.async { self.wrist = wrist } }

    /// awake: the light moves
    func run() {
        queue.async {
            guard self.timer == nil else { return }
            if self.asleep {
                self.asleep = false
                self.wokeAt = Self.now
            }
            self.warmUp()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(3))
            t.setEventHandler { [weak self] in self?.tick() }
            self.timer = t
            t.resume()
        }
    }

    /// the app is not visible: no work at all
    func pause() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    /// always-on: one still picture for this minute
    func still(at date: Date) {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.asleep = true
            self.warmUp()
            self.draw(at: date, dimmed: 1, rows: V2(0.95, 0.95))
        }
    }

    /// gets the shapes of the other style ready before the crown needs them
    func prepareStyles(at date: Date) {
        for style in FlowStyle.allCases { prepare(Key(time: FlowTime(date), style: style)) }
    }

    // MARK: on the queue

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// the first picture already shows a full ring
    private func warmUp() {
        guard !warm else { return }
        warm = true
        for _ in 0..<75 { light.step() }
    }

    private func tick() {
        #if FLOW_METER
        if FlowMeter.shared.frozen {
            if wokeAt == nil, let c = clock, times(Date()).now == c.now { return }
            wokeAt = nil
            draw(at: Date(), dimmed: 0, rows: V2(1, 1))
            return
        }
        let began = FlowMeter.thread
        light.step(wrist: wrist?() ?? V2(0, 0))
        let lit = FlowMeter.thread
        defer { FlowMeter.shared.frame(light: lit - began, picture: FlowMeter.thread - lit) }
        #else
        light.step(wrist: wrist?() ?? V2(0, 0))
        #endif
        var dimmed: Float = 0, rows = V2(1, 1)
        if let w = wokeAt {
            let t = Self.now - w
            dimmed = FlowCurve.waking(t)
            rows = FlowCurve.rows(t)
            if t > 3 {
                wokeAt = nil
                rows = V2(1, 1)
            }
        }
        draw(at: Date(), dimmed: dimmed, rows: rows)
    }

    private func draw(at date: Date, dimmed: Float, rows: V2) {
        let look = self.look
        let shape = field(Key(time: times(date).now, style: look.shownStyle))
        let setup = FlowGlass.Setup(rows: rows, rim: 1.5 + 0.5 * dimmed, thinner: look.thinner)
        renderer.draw(light: light, field: shape, look: look, setup: setup, dimmed: dimmed)
        if let image = renderer.image() {
            DispatchQueue.main.async { self.show?(image) }
        }
    }

    /// Hour and minute, looked up once a second: asking the calendar for every picture costs more than it should.
    private func times(_ date: Date) -> (second: Double, now: FlowTime, soon: FlowTime) {
        let second = date.timeIntervalSinceReferenceDate.rounded(.down)
        if let c = clock, c.second == second { return c }
        let c = (second: second, now: FlowTime(date), soon: FlowTime(date.addingTimeInterval(8)))
        clock = c
        // the next minute is ready before it starts
        if c.soon != c.now { prepare(Key(time: c.soon, style: look.shownStyle)) }
        return c
    }

    // MARK: shapes

    private func stored(_ key: Key) -> FlowField? {
        lock.lock()
        defer { lock.unlock() }
        return fields[key]
    }

    private func keep(_ field: FlowField, _ key: Key) {
        lock.lock()
        defer { lock.unlock() }
        if fields[key] == nil { order.append(key) }
        fields[key] = field
        while order.count > 4 { fields[order.removeFirst()] = nil }
    }

    private func field(_ key: Key) -> FlowField {
        if let f = stored(key) { return f }
        let f = FlowField(hour: key.time.hour, minute: key.time.minute, style: key.style)
        keep(f, key)
        return f
    }

    private func prepare(_ key: Key) {
        shapes.async {
            guard self.stored(key) == nil else { return }
            self.keep(FlowField(hour: key.time.hour, minute: key.time.minute, style: key.style), key)
        }
    }
}
