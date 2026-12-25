import CoreGraphics
import Foundation

/// Runs the light and draws the face, 30 pictures a second. Everything happens on its own queue.
final class FlowEngine: @unchecked Sendable {
    /// called on the main thread
    var show: ((CGImage) -> Void)?

    private let queue = DispatchQueue(label: "flow.engine", qos: .userInteractive)
    private let shapes = DispatchQueue(label: "flow.shapes", qos: .utility)
    private let light = FlowLight()
    private let renderer = FlowRenderer()
    private var timer: DispatchSourceTimer?
    private var look = FlowLook()
    private var push = V2(0, 0)
    private var wokeAt: Double?
    private var asleep = false
    private var warm = false

    private struct Key: Hashable { var time: FlowTime; var style: FlowStyle }
    private let lock = NSLock()
    private var fields: [Key: FlowField] = [:]
    private var order: [Key] = []

    // MARK: from the main thread

    func set(look: FlowLook) { queue.async { self.look = look } }
    func set(push: V2) { queue.async { self.push = push } }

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
            self.push = V2(0, 0)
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
        light.step(wrist: push)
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
        let shape = field(Key(time: FlowTime(date), style: look.shownStyle))
        let setup = FlowGlass.Setup(rows: rows, rim: 1.5 + 0.5 * dimmed, thinner: look.thinner)
        renderer.draw(light: light, field: shape, look: look, setup: setup, dimmed: dimmed)
        if let image = renderer.image() {
            DispatchQueue.main.async { self.show?(image) }
        }
        // the next minute is ready before it starts
        let soon = date.addingTimeInterval(8)
        let next = Key(time: FlowTime(soon), style: look.shownStyle)
        if next.time != FlowTime(date) { prepare(next) }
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
