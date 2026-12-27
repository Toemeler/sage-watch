import Foundation
import Observation

/// A way to the lamp: over the internet (`FlowSwitchWay`), through the iPhone (`FlowPhoneWay`), or one after the other (`LampRoute`).
protocol LampWay {
    /// so long the crown has to rest before its value is sent, in seconds
    var rest: Double { get }
    /// so many commands it takes in a minute
    var perMinute: Int { get }
    /// `until`: nobody waits for the answer after that, and nothing may be switched any more
    /// not `proven`: somebody has told the lamp something a moment ago, it is not known yet whether it has done it
    func read(until: Date) async throws -> LampReport
    /// comes back when the lamp has done it, or at least the way has passed it on: then the report is not `proven`
    func send(_ command: LampCommand, until: Date) async throws -> LampReport
    /// After a report that was not `proven`: what the lamp itself says some seconds later, whether it is what was wished or not.
    /// nil: not known, which is no error.
    func check(_ wish: LampState) async -> LampReport?
}

extension LampWay {
    var rest: Double { 0 }
    var perMinute: Int { .max }
    func check(_ wish: LampState) async -> LampReport? { nil }
}

/// All the screen needs. Between `close` and `open` nothing runs, and the lamp is only asked after something has happened.
/// Never more than one command is under way and one waits, the newest: the lamp follows the crown as fast as it can.
@MainActor
@Observable
final class LampControl {
    enum Phase {
        case closed
        /// being asked what it does
        case reading
        case ready
        case sending
    }

    /// what the user sees: the wish at once, and the truth again if it did not work
    private(set) var state = LampState()
    private(set) var phase = Phase.closed
    private(set) var fault: LampFault?
    /// nil: the lamp has never told
    private(set) var skills: LampSkills?
    /// only what the lamp can really show
    var presets: [LampPreset] { Array(all.filter { can($0.tint) }.prefix(LampPreset.number.upperBound)) }
    /// brightness and colour the lamp had last, also from an earlier start
    var last: LampState { memory.last }

    /// called after every change
    @ObservationIgnored var changed: () -> Void = {}
    /// what the lamp said last
    @ObservationIgnored private(set) var confirmed = LampState()
    /// the newest command is not sent before
    @ObservationIgnored private(set) var due = Date.distantPast
    /// the last command was only passed on, at this time; nil: the lamp itself has answered
    @ObservationIgnored private(set) var promised: Date?

    private var all: [LampPreset]
    private let way: LampWay
    private let memory: LampMemory
    private let fresh: Double
    /// open: what happens is seen
    @ObservationIgnored private var wanted = false
    /// when the lamp said something last
    @ObservationIgnored private var heard = Date.distantPast
    @ObservationIgnored private var pending: LampCommand?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var checker: Task<Void, Never>?
    /// when the last commands were sent
    @ObservationIgnored private var sent: [Date] = []
    /// goes up with every reading and every wish: an answer from before does not cover what came after it
    @ObservationIgnored private var turn = 0

    /// `fresh`: so many seconds it is believed what the lamp said last
    init(way: LampWay, memory: LampMemory = LampMemory(), fresh: Double = LightDesign.fresh) {
        self.way = way
        self.memory = memory
        self.fresh = fresh
        skills = memory.skills
        all = memory.presets
    }

    func open() {
        guard !wanted else { return }
        wanted = true
        if worker == nil, Date().timeIntervalSince(heard) > fresh {
            state = LampState()
            confirmed = state
        }
        fault = nil
        read()
    }

    /// What was chosen last still goes to the lamp.
    func close() {
        wanted = false
        checker?.cancel()
        if phase == .ready { phase = .closed }
    }

    /// once more, after it did not work
    func ask() {
        guard wanted, phase == .ready else { return }
        fault = nil
        read()
    }

    /// as bright as it is on the screen
    func set(on: Bool) { wish(LampCommand(on: on, level: skills?.level ?? true ? state.level : nil)) }

    /// percent
    func set(level: Int) {
        if skills?.level ?? true { wish(LampCommand(on: true, level: level), after: way.rest) }
    }

    func set(tint: LampTint, level: Int? = nil) {
        guard can(tint) else { return }
        var t = tint
        if case let .white(k) = tint, let range = skills?.white { t = .white(min(range.upperBound, max(range.lowerBound, k))) }
        let lit = state.on == true
        wish(LampCommand(on: true, level: skills?.level ?? true ? level ?? (lit ? nil : state.level) : nil, tint: t, colourOnly: lit))
    }

    func use(_ preset: LampPreset) { set(tint: preset.tint, level: preset.level) }

    /// picked on the iPhone
    func offer(_ presets: [LampPreset]) {
        guard presets != all else { return }
        all = presets
        memory.presets = presets
        changed()
    }

    // MARK: inside

    private func can(_ tint: LampTint) -> Bool { skills?.can(tint) ?? true }
    private static var end: Date { Date().addingTimeInterval(LightDesign.lampFails) }

    private func read() {
        turn += 1
        checker?.cancel()
        phase = .reading
        changed()
        let mine = turn, before = worker
        Task {
            // a last command from before comes first
            await before?.value
            do {
                let r = try await way.read(until: Self.end)
                take(r, mine)
                if !r.proven { follow(state, mine) }
            } catch { fail(LampFault(error), mine) }
        }
    }

    private func wish(_ c: LampCommand, after rest: Double = 0) {
        guard phase != .closed else { return }
        turn += 1
        checker?.cancel()
        pending = pending?.followed(by: c) ?? c
        due = Date().addingTimeInterval(rest)
        state = c.applied(to: state)
        fault = nil
        phase = .sending
        changed()
        if worker == nil { worker = Task { await work() } }
    }

    private func work() async {
        while let c = pending {
            let left = max(due.timeIntervalSinceNow, untilNext())
            if left > 0 {
                // in small pieces: the switch does not wait for the crown
                try? await Task.sleep(nanoseconds: UInt64(min(left, 0.05) * 1e9))
                continue
            }
            pending = nil
            let mine = turn, began = Date()
            sent.append(began)
            do {
                var report = try await way.send(c, until: Self.end)
                report.state = report.state.filled(from: c.applied(to: confirmed))
                confirmed = report.state
                heard = Date()
                take(report, mine, promised: report.proven ? nil : began)
                if !report.proven { follow(state, mine) }
            } catch {
                // the newer wish may only be a brightness: what did not arrive goes along with it
                if let newer = pending {
                    pending = c.followed(by: newer)
                } else {
                    let why = LampFault(error), wished = c.applied(to: confirmed)
                    fail(why, mine)
                    if why.unsure { follow(wished, mine) }
                }
            }
        }
        worker = nil
    }

    /// asks later what the lamp really does, only while it is open
    private func follow(_ wish: LampState, _ mine: Int) {
        guard mine == turn, wanted, wish.on != nil else { return }
        checker = Task {
            guard var r = await way.check(wish), mine == turn, wanted else { return }
            r.state = r.state.filled(from: state)
            fault = nil
            take(r, mine)
        }
    }

    /// seconds until the way takes another command
    private func untilNext() -> Double {
        let now = Date()
        sent.removeAll { now.timeIntervalSince($0) >= 60 }
        return sent.count < way.perMinute ? 0 : 60 - now.timeIntervalSince(sent[sent.count - way.perMinute])
    }

    private func take(_ r: LampReport, _ mine: Int, promised began: Date? = nil) {
        promised = began
        if let s = r.skills, s != skills {
            skills = s
            memory.skills = s
        }
        if let p = r.presets, p != all {
            all = p
            memory.presets = p
        }
        guard mine == turn else { return changed() }
        heard = Date()
        confirmed = r.state
        state = r.state
        if memory.last != state { memory.last = state }
        rest()
    }

    private func fail(_ f: LampFault, _ mine: Int) {
        guard mine == turn else { return }
        state = confirmed
        fault = f
        rest()
    }

    private func rest() {
        phase = .ready
        changed()
        // `changed` may have had another wish
        if !wanted, phase == .ready { phase = .closed }
    }
}
