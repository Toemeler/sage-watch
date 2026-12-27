import XCTest
@testable import SageFlow

/// The behaviour of the light mode: finger, crown, a lamp that answers late, and closing by itself. No picture, so these
/// tests also run on Linux (Perf/quick_linux.sh).
final class LightModeTests: XCTestCase {
    private typealias L = LightDesign

    @MainActor
    private final class Pretend: LampWay {
        var state: LampState, delay: Double, fails = false, promises = false
        var got: [LampCommand] = [], reads = 0

        init(_ state: LampState = LampState(on: false, level: 40, tint: .white(2700)), delay: Double = 0.03) {
            self.state = state
            self.delay = delay
        }

        func read(until: Date) async throws -> LampReport {
            reads += 1
            try await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            if fails { throw LampFault.noAnswer }
            return LampReport(state: state)
        }

        func send(_ c: LampCommand, until: Date) async throws -> LampReport {
            got.append(c)
            try await Task.sleep(nanoseconds: UInt64(delay * 1e9))
            if fails { throw LampFault.noAnswer }
            state = c.applied(to: state)
            return LampReport(state: state, proven: !promises)
        }
    }

    @MainActor
    private func mode(_ lamp: Pretend, away: Double = 30, stay: Double = 0.3) -> LightMode {
        let name = "light-test-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return LightMode(control: LampControl(way: lamp, memory: LampMemory(store: UserDefaults(suiteName: name)!)), away: away, stay: stay)
    }

    @MainActor
    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    /// everything is there and can be touched
    @MainActor
    private func opened(_ m: LightMode) async throws {
        m.open()
        try await wait("there") { m.motion.seen.at(LightMode.now) > 0.95 }
    }

    @MainActor
    private func tap(_ m: LightMode, _ x: Double, _ y: Double) {
        m.down(x, y)
        m.up(x, y)
    }

    @MainActor
    private func tapLever(_ m: LightMode) { tap(m, L.switch[0], L.switch[1]) }

    // MARK: movement

    /// the formula against the same spring in small steps, also with a new goal on the way
    func testSpring() {
        for response in [0.16, 0.38, 0.47] {
            var s = LightSpring(0, response), x = 0.0, v = 0.0, to = 0.0
            let w = 2 * Double.pi / response, dt = 1e-5
            s.go(1, wait: 0.05, at: 10)
            for i in 0..<60_000 {
                let t = Double(i) * dt
                if i == 5000 { to = 1 }
                if i == 17_000 {
                    s.go(0.3, at: 10 + t)
                    to = 0.3
                }
                if i % 500 == 0 { XCTAssertEqual(s.at(10 + t), x, accuracy: 0.002) }
                v += (-2 * w * v - w * w * (x - to)) * dt
                x += v * dt
            }
            XCTAssertEqual(s.at(13), 0.3, "it comes to rest")
        }
        var bar = LightSpring(0, 0.25)
        bar.go(1, at: 0)
        bar.then(0, 0.25, at: 1)
        XCTAssertEqual(bar.at(0.99), 1, accuracy: 0.001)
        XCTAssertEqual(bar.at(3), 0)
        XCTAssertEqual(bar.arrival(within: 0.004, after: 0), 0.3, accuracy: 0.1)
    }

    func testKnobGrowsOnceWhileItGlides() {
        var m = LightMotion(colour: [1, 1, 1], dots: [])
        XCTAssertEqual(m.grown(at: 5), 0)
        m.swelled = 5
        XCTAssertEqual(m.grown(at: 5), 0, accuracy: 0.001)
        XCTAssertEqual((0...47).map { m.grown(at: 5 + Double($0) / 100) }.max() ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(m.grown(at: 5 + L.swellTime), 0, accuracy: 0.001)
    }

    func testFogOnlyWhileTheLampIsLate() {
        var m = LightMotion(colour: [1, 1, 1], dots: [])
        XCTAssertEqual(m.milky(at: 100), 0)
        m.wait(since: 100, L.patience, at: 100)
        XCTAssertEqual(m.milky(at: 99.9 + L.patience), 0)
        XCTAssertEqual(m.milky(at: 100 + L.patience + L.breath[1]), L.breath[0], accuracy: 0.001)
        XCTAssertEqual(m.milky(at: 100 + L.patience + 2 * L.breath[1]), 0, accuracy: 0.001)
        // the answer is there, or something new is asked: the fog goes away from where it is
        for next in [nil, 100 + L.patience + 0.8] {
            var n = m
            let t = 100 + L.patience + 0.8, before = n.milky(at: t)
            XCTAssertGreaterThan(before, 0.5)
            n.wait(since: next, L.patience, at: t)
            XCTAssertEqual(n.milky(at: t), before, accuracy: 0.001)
            XCTAssertLessThan(n.milky(at: t + 0.1), before)
            XCTAssertGreaterThan(n.milky(at: t + 0.1), 0.1, "it does not jump")
            XCTAssertEqual(n.milky(at: t + 0.6), 0, accuracy: 0.001)
            // and once more, while it still goes away
            n.wait(since: next, L.patience, at: t + 0.1)
            XCTAssertGreaterThan(n.milky(at: t + 0.1), 0.1)
        }
    }

    func testPlaces() {
        XCTAssertEqual(LightPlaces.under(81, 109, colours: 5), .lever)
        XCTAssertEqual(LightPlaces.under(150, 20, colours: 5), .time)
        XCTAssertNil(LightPlaces.under(20, 40, colours: 5))
        for n in 3...5 {
            let row = LightPlaces.dots(n)
            for (i, x) in row.x.enumerated() { XCTAssertEqual(LightPlaces.under(x, L.dotsY, colours: n), .dot(i)) }
            // the ring around the last one stays on the screen, and the colours do not touch
            XCTAssertLessThanOrEqual(row.x[n - 1] + row.size / 2 + L.ringOut, 162)
            XCTAssertGreaterThanOrEqual(row.gap - row.size, L.dotRoom - 0.001)
        }
    }

    // MARK: finger

    @MainActor
    func testLever() async throws {
        let lamp = Pretend(), m = mode(lamp)
        XCTAssertEqual(lamp.reads, 0, "closed: nobody asks")
        tapLever(m)
        try await opened(m)
        try await wait("known") { m.known }
        XCTAssertFalse(m.on)
        tapLever(m)
        XCTAssertTrue(m.on, "the screen does not wait for the lamp")
        XCTAssertEqual(m.motion.knob.to, 1)
        XCTAssertEqual(m.motion.shine.to, 0, "its light only shows when the lamp has said so")
        try await wait("sent") { m.motion.shine.to > 0 }
        XCTAssertEqual(lamp.got, [LampCommand(on: true, level: 40)])
        // swiped to where it is already: nothing; to the other side: off
        m.down(81, 109)
        m.up(110, 109)
        XCTAssertTrue(m.on)
        m.down(81, 109)
        m.up(50, 150)
        XCTAssertFalse(m.on)
        try await wait("sent") { lamp.got.count == 2 && m.motion.shine.to == 0 }
        // let go somewhere else
        m.down(81, 109)
        m.up(84, 180)
        XCTAssertFalse(m.on)
        XCTAssertEqual(m.motion.press.to, 0)
    }

    /// tapped before anybody knows what the lamp does: the other way round, as soon as it is known
    @MainActor
    func testTappedBeforeItIsKnown() async throws {
        for real in [true, false] {
            let lamp = Pretend(LampState(on: real, level: 40), delay: 1), m = mode(lamp)
            try await opened(m)
            XCTAssertFalse(m.known)
            tapLever(m)
            XCTAssertEqual(lamp.got, [])
            try await wait("known") { m.known }
            XCTAssertEqual(m.on, !real)
            try await wait("sent") { lamp.got.count == 1 }
            XCTAssertEqual(lamp.got, [LampCommand(on: !real, level: 40)])
            m.close()
        }
        // closed again before the answer: it still counts
        let lamp = Pretend(LampState(on: true, level: 40), delay: 0.8), m = mode(lamp)
        try await opened(m)
        tapLever(m)
        m.close()
        try await wait("sent") { lamp.state.on == false }
        XCTAssertEqual(lamp.got, [LampCommand(on: false)])
    }

    @MainActor
    func testColours() async throws {
        let lamp = Pretend(), m = mode(lamp), row = LightPlaces.dots(5)
        try await opened(m)
        try await wait("known") { m.known }
        XCTAssertEqual(m.motion.dots.map { $0.ring.to }, [0, 1, 0, 0, 0], "the ring is around what the lamp shows")
        tap(m, row.x[3], L.dotsY)
        XCTAssertTrue(m.on, "a colour also switches on")
        XCTAssertEqual(m.motion.dots.map { $0.ring.to }, [0, 0, 0, 1, 0])
        try await wait("sent") { lamp.got.count == 1 }
        XCTAssertEqual(lamp.got, [LampCommand(on: true, level: 40, tint: LampPreset.start[3].tint)])
        XCTAssertEqual(m.motion.colour.map(\.to), LampPreset.start[3].tint.shown)
        tap(m, row.x[4], L.dotsY)
        try await wait("sent") { lamp.got.count == 2 }
        XCTAssertEqual(lamp.got.last, LampCommand(on: true, tint: LampPreset.start[4].tint, colourOnly: true))
        // a colour from somewhere else that is none of these: no ring, but the switch has it
        try await wait("done") { m.control.phase == .ready }
        lamp.state.tint = LampPreset.all[9].tint
        m.close()
        m.open()
        try await wait("read") { m.control.phase == .ready }
        XCTAssertEqual(m.motion.dots.map { $0.ring.to }, [0, 0, 0, 0, 0])
        XCTAssertEqual(m.motion.colour.map(\.to), LampPreset.all[9].tint.shown)
        m.turn(1)
        try await wait("sent") { lamp.got.count == 3 }
        XCTAssertNil(lamp.got.last?.tint, "the crown never sends a colour")
    }

    // MARK: crown

    @MainActor
    func testCrown() async throws {
        let lamp = Pretend(LampState(on: true, level: 40, tint: .white(2700))), m = mode(lamp)
        try await opened(m)
        try await wait("known") { m.known }
        m.turn(1)
        XCTAssertEqual(m.level, 0.41, accuracy: 0.0001, "slowly: 1 %")
        XCTAssertGreaterThan(m.motion.bar.to, 0)
        // spun: many steps in a short time
        let before = m.level
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 20_000_000)
            m.turn(1)
        }
        XCTAssertGreaterThan(m.level - before, 0.12)
        XCTAssertLessThanOrEqual(m.level - before, 0.2001, "never more than 4 % for a step")
        // the lamp only knows steps: the screen stays where the crown is, until the lamp does something else
        m.turn(-0.5)
        let mine = m.level
        for (says, shown) in [(Int((mine * 20).rounded()) * 5, mine), (90, 0.9)] {
            lamp.state.level = says
            m.close()
            m.open()
            try await wait("read") { m.control.phase == .ready }
            XCTAssertEqual(m.level, shown, accuracy: 0.0001)
        }
        for _ in 0..<40 { m.turn(-3) }
        XCTAssertEqual(m.level, L.darkest, accuracy: 0.0001)
        XCTAssertTrue(m.on, "the crown never switches off")
        try await wait("sent") { lamp.state.level == 10 }

        tapLever(m)
        m.turn(-2)
        XCTAssertFalse(m.on)
        try await Task.sleep(nanoseconds: 500_000_000)
        m.turn(1)
        XCTAssertTrue(m.on)
        XCTAssertEqual(m.level, 0.11, accuracy: 0.0001, "from off it starts from the darkest")
    }

    /// a full turn of the real crown: calm about 30 %, spun about 100 %
    @MainActor
    func testAFullTurn() async throws {
        for (seconds, least, most) in [(2.0, 0.28, 0.4), (0.35, 0.8, 1.21)] {
            let lamp = Pretend(LampState(on: true, level: 10, tint: .white(2700))), m = mode(lamp)
            try await opened(m)
            try await wait("known") { m.known }
            let start = Date()
            var turned = 0.0, sum = 0.0
            while turned < 1 {
                try await Task.sleep(nanoseconds: 15_000_000)
                let now = min(1, Date().timeIntervalSince(start) / seconds), before = m.level
                m.turn(turns: now - turned)
                sum += m.level - before
                turned = now
                // room to go on, it ends at 100 %
                if m.level > 0.6 {
                    let back = m.level
                    m.adjust(-0.4)
                    XCTAssertLessThan(m.level, back)
                }
            }
            XCTAssertGreaterThan(sum, least, "in \(seconds) s")
            XCTAssertLessThan(sum, most, "in \(seconds) s")
            m.close()
        }
    }

    /// turned before anybody knows how bright the lamp is
    @MainActor
    func testTurnedBeforeItIsKnown() async throws {
        let lamp = Pretend(LampState(on: true, level: 50), delay: 1), m = mode(lamp)
        try await opened(m)
        for _ in 0..<3 {
            m.turn(1)
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertFalse(m.known)
        try await wait("known") { m.known }
        XCTAssertGreaterThan(m.level, 0.52)
        XCTAssertLessThan(m.level, 0.63)
        try await wait("sent") { lamp.got.count == 1 }
        XCTAssertEqual(lamp.got.first?.level, Int((m.level * 100).rounded()))
    }

    // MARK: closing

    @MainActor
    func testClosesByItself() async throws {
        let lamp = Pretend(), m = mode(lamp, away: 1.5)
        try await opened(m)
        let start = Date()
        try await Task.sleep(nanoseconds: 500_000_000)
        m.turn(-1)
        try await wait("closed") { !m.active }
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 1.9, "counted from the last touch")
        try await wait("gone") { !m.motion.visible(at: LightMode.now) }
        XCTAssertEqual(m.motion.open.at(LightMode.now), 0)
        // a tap on the time
        try await opened(m)
        tap(m, 140, 25)
        XCTAssertFalse(m.active)
        // not under the finger
        try await opened(m)
        m.down(81, 109)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertTrue(m.active)
        m.cancel()
        XCTAssertEqual(m.motion.press.to, 0)
        try await wait("closed") { !m.active }
        XCTAssertFalse(m.on, "taken away: not a tap")
    }

    /// only passed on: the lamp needs a second, so its light is not shown before
    @MainActor
    func testShinesWhenTheLampDoes() async throws {
        let lamp = Pretend(), m = mode(lamp)
        try await opened(m)
        try await wait("known") { m.known }
        lamp.promises = true
        let start = LightMode.now
        tapLever(m)
        try await wait("passed on") { m.control.phase == .ready }
        XCTAssertGreaterThan(m.motion.shine.to, 0)
        XCTAssertEqual(m.motion.shine.at(start + L.lampLate - 0.1), 0)
        XCTAssertGreaterThan(m.motion.shine.at(start + L.lampLate + 0.6), 0.2)
        XCTAssertGreaterThan(m.motion.lit.at(start + 0.5), 0.9, "the switch itself does not wait")
    }

    /// while the lamp is late it stays open, and closes as soon as it has answered
    @MainActor
    func testStaysWhileTheLampIsLate() async throws {
        let lamp = Pretend(delay: 4.2), m = mode(lamp, away: 3.2)
        m.open()
        let start = Date()
        try await Task.sleep(nanoseconds: 3_600_000_000)
        XCTAssertTrue(m.active)
        XCTAssertGreaterThan(m.motion.milky(at: LightMode.now) + m.motion.milky(at: LightMode.now + 0.4), 0, "the knob breathes")
        try await wait("closed") { !m.active }
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 4.1)
        // and the next time, although it was waiting the last time
        lamp.delay = 0.03
        try await opened(m)
        XCTAssertTrue(m.active)
    }

    // MARK: when it does not work

    @MainActor
    func testSign() async throws {
        let lamp = Pretend(LampState(on: true, level: 40, tint: .white(2700))), m = mode(lamp)
        lamp.fails = true
        try await opened(m)
        try await wait("sign") { m.warning }
        XCTAssertFalse(m.known)
        lamp.fails = false
        try await wait("asked once more after the sign") { m.known }
        XCTAssertFalse(m.warning)
        XCTAssertTrue(m.on)

        lamp.fails = true
        tapLever(m)
        XCTAssertFalse(m.on)
        try await wait("sign") { m.warning }
        XCTAssertTrue(m.on, "back to what the lamp does")
        XCTAssertEqual(m.motion.shine.to, 0.4, accuracy: 0.001)
        let reads = lamp.reads
        try await wait("gone") { !m.warning }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(lamp.reads, reads, "what it does is known: nobody asks again")
    }

    /// Nobody can reach the lamp: it asks once more by itself, but it does not stay open because of that.
    @MainActor
    func testClosesWhenTheLampCannotBeReached() async throws {
        let lamp = Pretend(), m = mode(lamp, away: 1.2)
        lamp.fails = true
        m.open()
        try await wait("sign") { m.warning }
        let start = Date()
        try await wait("closed") { !m.active }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.8, "counted from the first time it did not work")
        XCTAssertGreaterThan(lamp.reads, 1)
        // the next time it is the same again
        m.open()
        try await wait("sign") { m.warning }
        XCTAssertTrue(m.active)
        try await wait("closed") { !m.active }
    }

    /// opened again a moment later: at once as it was, without the wide knob
    @MainActor
    func testOpenedAgain() async throws {
        let lamp = Pretend(LampState(on: true, level: 40, tint: .white(2700))), m = mode(lamp)
        try await opened(m)
        try await wait("known") { m.known }
        m.close()
        try await wait("gone") { !m.motion.visible(at: LightMode.now) }
        lamp.delay = 0.5
        m.open()
        XCTAssertTrue(m.known)
        XCTAssertEqual(m.motion.known.at(LightMode.now), 1)
        XCTAssertEqual(m.motion.knob.at(LightMode.now), 1)
        XCTAssertNil(m.motion.waiting)
        try await wait("read again") { lamp.reads == 2 && m.control.phase == .ready }
        XCTAssertTrue(m.known)
    }
}
