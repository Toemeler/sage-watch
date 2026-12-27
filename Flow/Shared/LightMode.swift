import Foundation
import Observation

/// The light mode without its looks: what finger and crown do, what is shown of the lamp, and when it closes.
/// While it is closed nothing runs and nobody is asked.
@MainActor
@Observable
final class LightMode {
    private typealias L = LightDesign

    private(set) var active = false
    /// it did not work: a red sign on the knob for a moment
    private(set) var warning = false
    let control: LampControl

    /// gets every change of what moves
    @ObservationIgnored var show: (LightMotion) -> Void = { _ in }
    @ObservationIgnored private(set) var motion: LightMotion

    /// what the user sees: the wish at once, and what the lamp says as soon as it does
    private(set) var known = false
    private(set) var on = false
    /// 0...1, finer than what the lamp is told
    private(set) var level: Double
    @ObservationIgnored private var tint: LampTint
    /// tapped and turned before the lamp has answered: used on what it really does
    @ObservationIgnored private var flip = false
    @ObservationIgnored private var spun = 0.0

    @ObservationIgnored private var lamp = LampState()
    @ObservationIgnored private var warned = false
    /// how often it did not work since it is open
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var pressed: LightPlaces.Place?
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var turned = 0.0
    @ObservationIgnored private var pace = 0.0
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var sign: Task<Void, Never>?
    /// it should have closed, but the lamp was late
    @ObservationIgnored private var overdue = false
    private let away: Double
    private let stay: Double

    /// `away`, `stay`: shorter only for the tests
    init(control: LampControl, away: Double = LightDesign.away, stay: Double = LightDesign.signStay) {
        self.control = control
        self.away = away
        self.stay = stay
        let last = control.last
        let first = last.tint ?? control.presets.first?.tint ?? .white(2700)
        level = last.level.map { Double($0) / 100 } ?? LightDesign.firstLevel
        tint = first
        motion = LightMotion(colour: first.shown, dots: control.presets.map { $0.tint.shown })
        motion.level.set(level)
        control.changed = { [weak self] in self?.follow() }
    }

    static var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: in and out

    func open() {
        guard !active else { return }
        active = true
        overdue = false
        flip = false
        spun = 0
        warned = false
        tries = 0
        control.open()
        let t = Self.now
        motion.open.go(1, L.open, at: t)
        motion.seen.go(1, L.come, wait: L.switchAfter, at: t)
        for i in motion.dots.indices { motion.dots[i].seen.go(1, L.come, wait: L.dotsAfter + L.next * Double(i), at: t) }
        touch()
        show(motion)
    }

    func close() {
        guard active else { return }
        active = false
        warning = false
        pressed = nil
        idle?.cancel()
        sign?.cancel()
        control.close()
        let t = Self.now
        motion.open.go(0, L.open, wait: motion.seen.at(t) > 0.05 ? L.digitsAfter : 0, at: t)
        motion.seen.go(0, L.leave, at: t)
        motion.press.go(0, L.leave, at: t)
        motion.bar.go(0, L.leave, at: t)
        for i in motion.dots.indices {
            motion.dots[i].seen.go(0, L.leave, at: t)
            motion.dots[i].press.go(0, L.leave, at: t)
        }
        show(motion)
    }

    /// closes by itself some seconds after the last touch, but not while the lamp is late
    private func touch() {
        overdue = false
        idle?.cancel()
        idle = Task { [weak self, away] in
            guard (try? await Task.sleep(nanoseconds: UInt64(away * 1e9))) != nil, let self, self.active else { return }
            // the finger is still down
            if self.pressed != nil { return self.touch() }
            if let since = self.motion.waiting, Self.now - since >= L.patience { self.overdue = true } else { self.close() }
        }
    }

    // MARK: finger and crown

    func down(_ x: Double, _ y: Double) {
        guard active else { return }
        touch()
        let t = Self.now
        pressed = motion.seen.at(t) < 0.5 ? nil : LightPlaces.under(x, y, colours: motion.dots.count)
        start = x
        switch pressed {
        case .lever: motion.press.go(1, L.press, at: t)
        case let .dot(i): motion.dots[i].press.go(1, L.press, at: t)
        default: return
        }
        show(motion)
    }

    func up(_ x: Double, _ y: Double) {
        guard active, let what = pressed else { return }
        touch()
        pressed = nil
        let t = Self.now, there = LightPlaces.under(x, y, colours: motion.dots.count) == what
        switch what {
        case .lever:
            motion.press.go(0, L.press, at: t)
            show(motion)
            let far = x - start, swiped = abs(far) > L.swipe
            if swiped, known { turn(on: far > 0) } else if there || swiped { toggle() }
        case let .dot(i):
            motion.dots[i].press.go(0, L.press, at: t)
            show(motion)
            if there { choose(i) }
        case .time:
            if there { close() }
        }
    }

    /// the finger has left without coming up here
    func cancel() {
        guard let what = pressed else { return }
        pressed = nil
        let t = Self.now
        if what == .lever { motion.press.go(0, L.press, at: t) }
        if case let .dot(i) = what { motion.dots[i].press.go(0, L.press, at: t) }
        show(motion)
    }

    func toggle() {
        guard active else { return }
        if known { turn(on: !on) } else { flip.toggle() }
    }

    private func turn(on wanted: Bool) {
        if wanted != on { control.set(on: wanted) }
    }

    func choose(_ i: Int) {
        guard active, control.presets.indices.contains(i) else { return }
        touch()
        if !known {
            flip = false
            spun = 0
        }
        control.use(control.presets[i])
    }

    /// the crown of the watch, in full turns
    func turn(turns: Double) { turn(turns * L.crownClicks, reach: L.crownTurn / (L.crownClicks * L.crownStep[0])) }

    /// The crown, steps up are positive: 1 % when it is turned slowly, up to 4 % when it is spun, or `reach` times as much. It
    /// never switches off; turning up while the lamp is off starts from the darkest.
    func turn(_ steps: Double, reach: Double = 1) {
        guard active, steps != 0 else { return }
        touch()
        let t = Self.now, dt = t - turned, fast = abs(steps) / min(1, max(0.016, dt))
        turned = t
        pace = dt > 0.4 ? fast : 0.6 * pace + 0.4 * fast
        let spin = min(1, max(0, (pace - L.crownSpeed[0]) / (L.crownSpeed[1] - L.crownSpeed[0])))
        change(reach * steps * (L.crownStep[0] + (L.crownStep[1] - L.crownStep[0]) * spin))
    }

    /// VoiceOver's way to make it brighter or darker
    func adjust(_ by: Double) {
        guard active else { return }
        touch()
        change(by)
    }

    private func change(_ by: Double) {
        // how bright the lamp is, is not known yet
        if !known || (on && control.state.level == nil && control.phase != .ready) {
            spun += by
            return
        }
        guard control.skills?.level ?? true, on || by > 0 else { return }
        if !on { motion.level.set(L.darkest) }
        level = min(1, max(L.darkest, (on ? level : L.darkest) + by))
        control.set(level: Int((level * 100).rounded()))
        let t = Self.now
        motion.bar.go(1, L.barFade, at: t)
        motion.bar.then(0, L.barFade, at: motion.level.arrival(within: 0.004, after: t) + L.barStay)
        show(motion)
    }

    // MARK: the lamp

    /// After every change of the lamp's state. Also when it is closed already: a tap from before still counts, and what has
    /// happened since is there when it opens again.
    private func follow() {
        let s = control.state, t = Self.now
        if !known, let real = s.on, flip {
            flip = false
            return control.set(on: !real)
        }
        look(control.presets.map { $0.tint })
        // the crown may stand between two steps of the lamp: then the screen stays where the crown is
        if let l = s.level, !known || Self.step(Double(l) / 100) != Self.step(level) { level = Double(l) / 100 }
        tint = s.tint ?? tint
        let colour = tint.shown
        if let now = s.on {
            if !motion.visible(at: t) {
                motion.known.set(1)
                motion.knob.set(now ? 1 : 0)
            } else if known {
                if now != on { motion.swelled = t }
            } else {
                // the wide drop draws together on the side where the switch stands
                if motion.known.at(t) < 0.01 {
                    motion.knob.set(now ? 1 : 0)
                    if s.level != nil { motion.level.set(level) }
                    for i in 0..<3 { motion.colour[i].set(colour[i]) }
                }
                motion.known.go(1, at: t)
            }
            known = true
            on = now
            motion.knob.go(now ? 1 : 0, at: t)
            motion.lit.go(now ? 1 : 0, at: t)
        } else if known || motion.known.to > 0 {
            forget(t)
        }
        motion.level.go(level, at: t)
        for i in 0..<3 { motion.colour[i].go(colour[i], at: t) }
        for (i, p) in control.presets.enumerated() { motion.dots[i].ring.go(known && p.tint == s.tint ? 1 : 0, at: t) }
        answer(t)
        wait(t)
        show(motion)
        if spun != 0, known, s.level != nil || control.phase == .ready {
            let by = spun
            spun = 0
            change(by)
        }
    }

    private static func step(_ level: Double) -> Int { Int((level / L.levelStep).rounded()) }

    /// other colours than before
    private func look(_ tints: [LampTint]) {
        let shown = tints.map { $0.shown }
        guard shown != motion.dots.map({ $0.tint }) else { return }
        let seen = motion.dots.first?.seen ?? motion.seen
        motion.dots = shown.map { LightMotion.Dot(tint: $0, seen: seen) }
    }

    /// nothing is known: no light, no ring around a colour
    private func forget(_ t: Double) {
        known = false
        let visible = motion.visible(at: t)
        func out(_ s: inout LightSpring) { if visible { s.go(0, at: t) } else { s.set(0) } }
        out(&motion.known)
        out(&motion.lit)
        out(&motion.shine)
        lamp = LampState()
    }

    /// Only when the lamp has said it, its light also falls around the switch. If the wish was only passed on, not before the
    /// lamp can have done it.
    private func answer(_ t: Double) {
        let said = control.confirmed
        guard said != lamp, let on = said.on else { return }
        lamp = said
        let colour = (said.tint ?? tint).shown, dark = motion.shine.at(t) == 0
        let soon = control.promised.map { max(0, L.lampLate + $0.timeIntervalSinceNow) } ?? 0
        for i in 0..<3 { if on, dark { motion.halo[i].set(colour[i]) } else { motion.halo[i].go(colour[i], wait: soon, at: t) } }
        motion.shine.go(on ? said.level.map { Double($0) / 100 } ?? level : 0, wait: soon, at: t)
    }

    private func wait(_ t: Double) {
        let start: Double?
        switch control.phase {
        case .sending: start = t + control.due.timeIntervalSinceNow
        case .reading: start = known ? nil : motion.waiting ?? t
        case .ready, .closed: start = nil
        }
        motion.wait(since: start, known ? L.patience : L.patienceFirst, at: t)
        if control.fault == nil {
            warned = false
            warning = false
        } else if !warned {
            warned = true
            if active { warn() }
        }
        if active, overdue, motion.waiting == nil { close() }
    }

    private func warn() {
        warning = true
        if !known {
            flip = false
            spun = 0
        }
        // while nothing is known it asks once more by itself, but it does not stay open for ever because of that
        if known || tries == 0 { touch() }
        tries += 1
        sign?.cancel()
        sign = Task { [weak self, stay] in
            guard (try? await Task.sleep(nanoseconds: UInt64(stay * 1e9))) != nil, let self, self.active else { return }
            self.warning = false
            if !self.known { self.control.ask() }
        }
    }
}
