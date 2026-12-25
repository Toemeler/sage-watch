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
    /// always-on; `sleptAt` is set during the way there
    private var asleep = false
    private var sleptAt: Double?
    /// while the look is being changed the light stands still, like Apple's
    private var editing = false
    private var warm = false
    private var clock: (second: Double, now: FlowTime, soon: FlowTime)?

    private struct Key: Hashable { var time: FlowTime; var style: FlowStyle }
    private let lock = NSLock()
    private var fields: [Key: FlowField] = [:]
    private var order: [Key] = []
    /// the newest picture, until the main thread takes it
    private var ready: CGImage?

    // MARK: from the main thread

    func set(look: FlowLook) { queue.async { self.look = look } }
    /// asked once per picture, on the queue of the engine: how the wrist pushes the light
    func set(wrist: (() -> V2)?) { queue.async { self.wrist = wrist } }
    func set(editing: Bool) { queue.async { self.editing = editing } }

    /// awake: the light moves
    func run() {
        queue.async {
            if self.asleep {
                self.asleep = false
                self.sleptAt = nil
                self.wokeAt = Self.now
            }
            guard self.timer == nil else { return }
            self.warmUp()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(3))
            t.setEventHandler { [weak self] in self?.tick() }
            self.timer = t
            t.resume()
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        sleptAt = nil
    }

    /// the app is not visible: no work at all
    func pause() { queue.async { self.stop() } }

    /// always-on: the light comes to rest within a second, then one still picture per minute
    func still(at date: Date) {
        queue.async {
            self.warmUp()
            if !self.asleep {
                self.asleep = true
                self.wokeAt = nil
                if self.timer != nil { self.sleptAt = Self.now }
            }
            // on the way there the timer draws
            if self.sleptAt == nil { self.rest(at: date) }
        }
    }

    private func rest(at date: Date) {
        stop()
        draw(at: date, dimmed: 1, rows: V2(0.95, 0.95))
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
        let frozen = FlowMeter.shared.frozen
        if frozen, sleptAt == nil, wokeAt == nil, let c = clock, times(Date()).now == c.now { return }
        let began = FlowMeter.thread
        var lit = began
        defer { FlowMeter.shared.frame(light: lit - began, picture: FlowMeter.thread - lit) }
        #else
        let frozen = false
        #endif
        var dimmed: Float = 0, home: Float = 0, rows = V2(1, 1)
        if let start = sleptAt {
            let t = Self.now - start
            if t >= 1.5 { return rest(at: Date()) }
            dimmed = FlowCurve.sleeping(t)
            home = FlowCurve.home(t)
            rows = FlowCurve.shrinking(t)
        } else if let start = wokeAt {
            let t = Self.now - start
            dimmed = FlowCurve.waking(t)
            home = FlowCurve.leaving(t)
            rows = FlowCurve.rows(t)
            if t > 3 {
                wokeAt = nil
                rows = V2(1, 1)
            }
        }
        if dimmed < 1, !frozen {
            // on the way into always-on the wrist no longer counts
            let push = sleptAt == nil ? wrist?() ?? V2(0, 0) : V2(0, 0)
            light.step(wrist: push, speed: editing ? 0 : 1 - dimmed, centre: home, turn: FlowCurve.turn(dimmed))
        }
        #if FLOW_METER
        lit = FlowMeter.thread
        #endif
        draw(at: Date(), dimmed: dimmed, rows: rows)
    }

    private func draw(at date: Date, dimmed: Float, rows: V2) {
        let look = self.look
        let shape = field(Key(time: times(date).now, style: look.shownStyle))
        let setup = FlowGlass.Setup(rows: rows, rim: 1.5 + 0.5 * dimmed)
        renderer.draw(light: light, field: shape, look: look, setup: setup, dimmed: dimmed)
        if let image = renderer.image() { hand(over: image) }
    }

    /// If the main thread is busy for a while, it then gets only the newest picture, not all that came in between.
    private func hand(over image: CGImage) {
        lock.lock()
        let asked = ready != nil
        ready = image
        lock.unlock()
        guard !asked else { return }
        DispatchQueue.main.async {
            self.lock.lock()
            let newest = self.ready
            self.ready = nil
            self.lock.unlock()
            if let newest { self.show?(newest) }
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
