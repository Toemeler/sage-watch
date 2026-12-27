import XCTest
@testable import SageFlow

/// The lamp, always a pretended one. No picture and no network, so these tests also run on Linux (Perf/quick_linux.sh).
final class FlowLampTests: XCTestCase {
    private let all = LampSkills(level: true, white: 2200...6500, colour: true)

    /// takes a moment for everything, like the real one
    @MainActor
    private final class Pretend: LampWay {
        var state = LampState(on: true, level: 40, tint: .white(2700))
        var skills: LampSkills?, presets: [LampPreset]?
        /// what goes wrong with the next ones, in order
        var faults: [LampFault?] = []
        var got: [LampCommand] = [], reads = 0, atOnce = 0
        /// the lamp is only told, and says later itself what it does, or nothing
        var promises = false, later: LampState?, checks = 0
        /// somebody else has told it something a moment ago
        var busy = false
        private var inside = 0
        nonisolated let rest: Double, perMinute: Int

        init(_ skills: LampSkills, rest: Double = 0, perMinute: Int = .max) {
            self.skills = skills
            self.rest = rest
            self.perMinute = perMinute
        }

        func check(_ wish: LampState) async -> LampReport? {
            guard (try? await Task.sleep(nanoseconds: 100_000_000)) != nil else { return nil }
            checks += 1
            return later.map { LampReport(state: $0) }
        }

        func read(until: Date) async throws -> LampReport {
            reads += 1
            let now = state
            try await moment()
            return LampReport(state: now, skills: skills, presets: presets, proven: !busy)
        }

        func send(_ c: LampCommand, until: Date) async throws -> LampReport {
            got.append(c)
            inside += 1
            atOnce = max(atOnce, inside)
            defer { inside -= 1 }
            try await moment()
            state = c.applied(to: state)
            return LampReport(state: state, proven: !promises)
        }

        private func moment() async throws {
            let fault = faults.isEmpty ? nil : faults.removeFirst()
            try await Task.sleep(nanoseconds: 30_000_000)
            if let fault { throw fault }
        }
    }

    private func empty() -> LampMemory {
        let name = "lamp-test-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return LampMemory(store: UserDefaults(suiteName: name)!)
    }

    @MainActor
    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    @MainActor
    private func opened(_ lamp: Pretend, _ memory: LampMemory) async throws -> LampControl {
        let c = LampControl(way: lamp, memory: memory)
        c.open()
        XCTAssertEqual(c.phase, .reading)
        XCTAssertNil(c.state.on, "nothing is known yet")
        try await wait("read") { c.phase == .ready }
        return c
    }

    // MARK: colours and commands

    func testColours() {
        for (hue, r, g, b) in [(0, 255, 0, 0), (60, 255, 255, 0), (120, 0, 255, 0), (180, 0, 255, 255), (240, 0, 0, 255), (300, 255, 0, 255)] {
            let c = LampTint.colour(hue: hue, saturation: 100).rgb
            XCTAssertEqual([c?.red, c?.green, c?.blue], [r, g, b])
        }
        for hue in stride(from: 0, to: 360, by: 7) {
            for saturation in [40, 75, 100] {
                let c = LampTint.colour(hue: hue, saturation: saturation).rgb!
                guard case let .colour(h, s)? = LampTint(red: c.red, green: c.green, blue: c.blue) else { return XCTFail("no colour") }
                XCTAssertLessThanOrEqual(min(abs(h - hue), 360 - abs(h - hue)), 1)
                XCTAssertLessThanOrEqual(abs(s - saturation), 1)
            }
        }
        XCTAssertNil(LampTint(red: 0, green: 0, blue: 0))
        XCTAssertNil(LampTint.white(2700).rgb)
    }

    func testCommandsStayInRange() {
        let c = LampCommand(on: true, level: 500, tint: .white(100))
        XCTAssertEqual(c.level, 100)
        XCTAssertEqual(c.tint, .white(2200))
        XCTAssertEqual(LampCommand(on: true, level: -3).level, 10)
        XCTAssertEqual(LampCommand(on: true, tint: .colour(hue: -10, saturation: 200)).tint, .colour(hue: 350, saturation: 100))
        XCTAssertEqual(LampCommand(on: false, level: 50, tint: .white(4000)), LampCommand(on: false), "off is only off")
    }

    func testTwoCommandsInOne() {
        let red = LampCommand(on: true, level: 30, tint: .colour(hue: 0, saturation: 100))
        XCTAssertEqual(red.followed(by: LampCommand(on: true, level: 80)), LampCommand(on: true, level: 80, tint: .colour(hue: 0, saturation: 100)))
        XCTAssertEqual(red.followed(by: LampCommand(on: false)), LampCommand(on: false))
        XCTAssertEqual(LampCommand(on: false).followed(by: LampCommand(on: true)), LampCommand(on: true))
    }

    // MARK: what the screen uses

    @MainActor
    func testCrownOnlySendsTheNewest() async throws {
        let lamp = Pretend(all), c = try await opened(lamp, empty())
        XCTAssertEqual(c.state, lamp.state)
        for level in 41...80 {
            c.set(level: level)
            XCTAssertEqual(c.state.level, level, "the screen does not wait")
            if level % 8 == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        }
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.state.level, 80)
        XCTAssertEqual(c.state.level, 80)
        XCTAssertLessThan(lamp.got.count, 12, "nothing piles up")
        XCTAssertEqual(lamp.atOnce, 1)
        XCTAssertNil(c.fault)
    }

    /// over the internet: only where the crown comes to rest, but the switch at once
    @MainActor
    func testWaitsForTheCrown() async throws {
        let lamp = Pretend(all, rest: 0.6), c = try await opened(lamp, empty())
        for level in 41...60 {
            c.set(level: level)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(lamp.got, [])
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.got, [LampCommand(on: true, level: 60)])
        c.set(level: 90)
        try await Task.sleep(nanoseconds: 60_000_000)
        c.set(on: false)
        let start = Date()
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.got.last, LampCommand(on: false))
        XCTAssertEqual(lamp.got.count, 2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.4)
        XCTAssertEqual(c.state.on, false)
    }

    @MainActor
    func testGoesBackWhenItDoesNotWork() async throws {
        let lamp = Pretend(all), c = try await opened(lamp, empty())
        lamp.faults = [.noPhone]
        c.set(on: false)
        XCTAssertEqual(c.state.on, false)
        XCTAssertEqual(c.phase, .sending)
        try await wait("failed") { c.phase == .ready }
        XCTAssertEqual(c.fault, .noPhone)
        XCTAssertEqual(c.state, lamp.state, "shows the truth again")
        XCTAssertEqual(lamp.got.count, 1, "does not try again by itself")
        c.set(on: false)
        XCTAssertNil(c.fault)
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.state.on, false)
    }

    @MainActor
    func testAFailedColourGoesAlongWithTheNextBrightness() async throws {
        let lamp = Pretend(all), c = try await opened(lamp, empty())
        lamp.faults = [.noAnswer]
        c.set(tint: .colour(hue: 225, saturation: 100))
        try await wait("under way") { lamp.got.count == 1 }
        c.set(level: 70)
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.got.last, LampCommand(on: true, level: 70, tint: .colour(hue: 225, saturation: 100)))
        XCTAssertEqual(c.state, lamp.state)
        XCTAssertNil(c.fault)
    }

    @MainActor
    func testNothingRunsWhileClosed() async throws {
        let lamp = Pretend(all), memory = empty()
        let c = LampControl(way: lamp, memory: memory)
        c.set(on: false)
        c.set(level: 20)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(lamp.got, [])
        XCTAssertEqual(lamp.reads, 0)

        c.open()
        c.open()
        try await wait("read") { c.phase == .ready }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(lamp.reads, 1, "once for each opening")

        c.set(level: 60)
        c.set(level: 90)
        c.close()
        try await wait("the last one still goes out") { lamp.state.level == 90 && c.phase == .closed }

        c.set(level: 30)
        c.open()
        try await wait("read") { c.phase == .ready }
        XCTAssertEqual(c.state.level, 90)
        XCTAssertEqual(lamp.reads, 2)
    }

    /// closed and opened again while a command is still under way: the lamp is read after it
    @MainActor
    func testOpenedAgainAtOnce() async throws {
        let lamp = Pretend(all), c = try await opened(lamp, empty())
        c.set(level: 77)
        try await wait("under way") { lamp.got.count == 1 }
        c.close()
        c.open()
        XCTAssertEqual(c.state.level, 77, "asked for a moment ago: still shown")
        try await wait("read") { c.phase == .ready }
        XCTAssertEqual(c.state.level, 77)
        XCTAssertEqual(lamp.reads, 2)
    }

    /// what the lamp said a moment ago is believed until it answers again, but not for long
    @MainActor
    func testRemembersForAMoment() async throws {
        let lamp = Pretend(all), memory = empty(), c = LampControl(way: lamp, memory: memory, fresh: 0.5)
        c.open()
        try await wait("read") { c.phase == .ready }
        c.close()
        XCTAssertEqual(c.phase, .closed)
        c.open()
        XCTAssertEqual(c.state, lamp.state)
        lamp.state.on = false
        try await wait("read") { c.phase == .ready }
        c.close()
        try await Task.sleep(nanoseconds: 700_000_000)
        c.open()
        XCTAssertEqual(c.state, LampState(), "nobody knows what has happened since")
        try await wait("read") { c.phase == .ready }
        XCTAssertEqual(c.state.on, false)
        XCTAssertEqual(LampControl(way: lamp, memory: memory).last, LampState(on: false, level: 40, tint: .white(2700)), "for the next start")
    }

    /// The way has only promised to tell the lamp: what it really did comes later.
    @MainActor
    func testChecksWhatTheLampDid() async throws {
        let lamp = Pretend(all), c = try await opened(lamp, empty())
        XCTAssertNil(c.promised)
        lamp.promises = true
        lamp.later = LampState(on: true, level: 60)
        c.set(level: 62)
        try await wait("accepted") { c.phase == .ready }
        XCTAssertEqual(c.state.level, 62)
        let promised = try XCTUnwrap(c.promised)
        XCTAssertLessThan(Date().timeIntervalSince(promised), 1)
        XCTAssertEqual(lamp.checks, 0, "the screen does not wait for it")
        try await wait("checked") { c.state.level == 60 }
        XCTAssertEqual(c.state.tint, .white(2700), "what it does not say stays")
        XCTAssertNil(c.promised)

        // it says nothing: that is no error
        lamp.later = nil
        c.set(on: false)
        try await wait("checked") { lamp.checks == 2 }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(c.state.on, false)
        XCTAssertNil(c.fault)
        XCTAssertEqual(c.phase, .ready)

        // a newer wish: nobody asks about the old one any more
        lamp.later = LampState(on: true, level: 30)
        c.set(on: true)
        try await wait("accepted") { c.phase == .ready }
        c.set(level: 30)
        try await wait("checked") { lamp.checks == 3 }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(lamp.checks, 3)
        XCTAssertNil(c.fault)
        XCTAssertEqual(c.state.level, 30)

        let checks = lamp.checks
        c.set(on: false)
        try await wait("accepted") { c.phase == .ready }
        c.close()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(lamp.checks, checks, "nothing runs while it is closed")
    }

    /// The lamp was told something a moment before it was opened here: shown at once, and what it really does as soon as it is known.
    @MainActor
    func testOpenedWhileTheLampIsBusy() async throws {
        let lamp = Pretend(all)
        lamp.busy = true
        lamp.later = LampState(on: false)
        let c = try await opened(lamp, empty())
        XCTAssertEqual(c.state, LampState(on: true, level: 40, tint: .white(2700)))
        try await wait("followed") { c.state.on == false }
        XCTAssertEqual(c.state, LampState(on: false, level: 40, tint: .white(2700)))
        XCTAssertEqual(lamp.reads, 1)
        XCTAssertEqual(lamp.got, [], "nothing is switched by looking")
    }

    /// No answer at all: the red sign, but the lamp may have done it all the same. A clear no is a no.
    @MainActor
    func testNoAnswerButDone() async throws {
        for (why, asked) in [(LampFault.noAnswer, 1), (.noInternet, 1), (.notPassed, 0), (.tooMany, 0)] {
            let lamp = Pretend(all), c = try await opened(lamp, empty())
            lamp.faults = [why]
            lamp.later = LampState(on: false)
            c.set(on: false)
            try await wait("failed") { c.phase == .ready }
            XCTAssertEqual(c.fault, why)
            XCTAssertEqual(c.state.on, true, "back to what is known")
            try await Task.sleep(nanoseconds: 250_000_000)
            XCTAssertEqual(lamp.checks, asked)
            XCTAssertEqual(c.state.on, asked == 0)
            XCTAssertEqual(c.fault, asked == 0 ? why : nil)
            c.close()
        }
    }

    /// only what was touched: the colour alone while the lamp is on, together with the brightness while it is off
    @MainActor
    func testOnlyWhatWasTouched() async throws {
        let lamp = Pretend(all), c = try await opened(lamp, empty())
        func sent() async throws -> LampCommand? {
            try await wait("sent") { c.phase == .ready }
            return lamp.got.last
        }
        c.set(tint: .colour(hue: 0, saturation: 100))
        var got = try await sent()
        XCTAssertEqual(got, LampCommand(on: true, tint: .colour(hue: 0, saturation: 100), colourOnly: true))
        c.set(on: false)
        got = try await sent()
        XCTAssertEqual(got, LampCommand(on: false))
        c.set(on: true)
        got = try await sent()
        XCTAssertEqual(got, LampCommand(on: true, level: 40), "as bright as it is on the screen")
        c.set(on: false)
        _ = try await sent()
        c.set(tint: .white(5000))
        got = try await sent()
        XCTAssertEqual(got, LampCommand(on: true, level: 40, tint: .white(5000)))
        // both before anything is sent: nothing gets lost
        XCTAssertEqual(LampCommand(on: true).followed(by: LampCommand(on: true, tint: .white(5000), colourOnly: true)), LampCommand(on: true, tint: .white(5000)))
        XCTAssertFalse(LampCommand(on: true, level: 30, tint: .white(5000), colourOnly: true).colourOnly)
    }

    /// Google allows only so many in a minute: the newest waits, nothing piles up
    @MainActor
    func testNotTooOften() async throws {
        let lamp = Pretend(all, perMinute: 3), c = try await opened(lamp, empty())
        for i in 1...6 {
            c.set(on: i % 2 == 0)
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        XCTAssertEqual(lamp.got.count, 3)
        XCTAssertEqual(c.phase, .sending)
        XCTAssertEqual(c.state.on, true, "the screen shows the newest wish")
    }

    /// closed before the lamp has answered: a wish made in answer to that still goes out
    @MainActor
    func testClosedWhileReading() async throws {
        let lamp = Pretend(all), c = LampControl(way: lamp, memory: empty())
        c.changed = { [unowned c] in if c.phase == .ready, c.state.on == true { c.set(on: false) } }
        c.open()
        c.close()
        try await wait("done") { c.phase == .closed }
        XCTAssertEqual(lamp.got, [LampCommand(on: false)])
        XCTAssertEqual(lamp.state.on, false)
    }

    @MainActor
    func testAnOldReadingDoesNotCoverAWish() async throws {
        let lamp = Pretend(all), memory = empty()
        memory.skills = all
        let c = LampControl(way: lamp, memory: memory)
        c.open()
        c.set(on: false)
        for _ in 0..<12 {
            XCTAssertEqual(c.state.on, false)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(c.phase, .ready)
        XCTAssertEqual(lamp.state.on, false)
    }

    @MainActor
    func testCannotRead() async throws {
        let lamp = Pretend(all), c = LampControl(way: lamp, memory: empty())
        lamp.faults = [.notMine]
        c.open()
        try await wait("failed") { c.phase == .ready }
        XCTAssertEqual(c.fault, .notMine)
        XCTAssertEqual(c.state, LampState(), "unknown stays unknown")
    }

    @MainActor
    func testShowsOnlyWhatTheLampCan() async throws {
        let lamp = Pretend(LampSkills(level: true, white: 2700...6500)), memory = empty()
        let c = LampControl(way: lamp, memory: memory)
        XCTAssertEqual(c.presets, LampPreset.start, "not told yet: what the user has picked")
        c.open()
        try await wait("read") { c.phase == .ready }
        XCTAssertEqual(c.presets.map(\.name), ["Kerzenlicht", "Warmweiß", "Tageslicht", "Kaltweiß"])
        c.set(tint: .colour(hue: 0, saturation: 100))
        XCTAssertEqual(c.phase, .ready, "a colour it does not have is not sent")
        c.set(tint: .white(2200))
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.got, [LampCommand(on: true, tint: .white(2700), colourOnly: true)])
    }

    @MainActor
    func testPresetsStayOnTheWatch() async throws {
        let lamp = Pretend(all), memory = empty()
        let mine = [LampPreset(name: "Lesen", tint: .white(4200), level: 80), LampPreset(name: "Film", tint: .colour(hue: 20, saturation: 90))]
        lamp.presets = mine
        let c = try await opened(lamp, memory)
        XCTAssertEqual(c.presets, mine)
        c.use(mine[0])
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.state, LampState(on: true, level: 80, tint: .white(4200)))
        c.use(mine[1])
        try await wait("sent") { c.phase == .ready }
        XCTAssertEqual(lamp.state, LampState(on: true, level: 80, tint: .colour(hue: 20, saturation: 90)), "the brightness stays")
        // started anew, without the iPhone
        XCTAssertEqual(LampControl(way: Pretend(all), memory: memory).presets, mine)

        memory.presets = mine + LampPreset.start
        XCTAssertEqual(LampControl(way: Pretend(all), memory: memory).presets.count, 5, "the row has room for five")
        let c2 = LampControl(way: Pretend(all), memory: memory)
        c2.offer(mine)
        XCTAssertEqual(c2.presets, mine, "picked on the iPhone just now")
        XCTAssertEqual(memory.presets, mine)
    }

    /// the numbers belong to the switch: the order must never change
    func testPalette() {
        XCTAssertEqual(LampPreset.all.map(\.name), ["Kerzenlicht", "Warmweiß", "Neutralweiß", "Tageslicht", "Kaltweiß", "Abendrot", "Rot", "Orange", "Gelb",
                                                    "Grün", "Türkis", "Tiefblau", "Blau", "Violett", "Pink"])
        XCTAssertEqual(LampPreset.start.compactMap { p in LampPreset.all.firstIndex(of: p) }, [0, 1, 3, 4, 12])
        XCTAssertEqual(Set(LampPreset.all.map(\.tint)).count, 15)
        XCTAssertEqual(Set(LampPreset.all.map(\.id)).count, 15)
        XCTAssertTrue(LampPreset.number.contains(LampPreset.start.count))
        let red = LampPreset.all[5].tint.rgb
        for (a, b) in zip([red?.red, red?.green, red?.blue], [255, 102, 56]) { XCTAssertEqual(Double(a ?? 0), Double(b), accuracy: 2) }
    }

    // MARK: between watch and iPhone

    /// what the system carries is a property list: once there and back
    private func carried(_ d: [String: Any]) throws -> [String: Any] {
        let data = try PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0)
        return try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testMessages() throws {
        for c in [LampCommand(on: false), LampCommand(on: true), LampCommand(on: true, level: 33), LampCommand(on: true, tint: .white(3000)),
                  LampCommand(on: true, level: 100, tint: .colour(hue: 300, saturation: 45))] {
            XCTAssertEqual(LampLink.command(try carried(LampLink.pack(c))), c)
        }
        XCTAssertNil(LampLink.command(["level": 50]), "without on or off it is no command")
        let r = LampReport(state: LampState(on: true, level: 55, tint: .white(2700)), skills: all, presets: LampPreset.start)
        XCTAssertEqual(try LampLink.report(try carried(LampLink.pack(r))), r)
        XCTAssertThrowsError(try LampLink.report([:]))
        for f in [LampFault.noNetwork, .notAllowed, .noAnswer, .notMine] {
            XCTAssertThrowsError(try LampLink.report(try carried(LampLink.pack(f)))) { XCTAssertEqual($0 as? LampFault, f) }
        }
    }

    // MARK: the iPhone's side

    /// a WiZ lamp that only exists here
    private final class Wiz {
        var mac = "aa0000000001", module = "ESP24_SHRGB_01", state: [String: Any] = ["state": true, "dimming": 40, "temp": 2700]
        var asked: [String] = [], silent = false

        func answer(_ question: Data, _ method: String) throws -> BulbAnswer.Result {
            asked.append(String(decoding: question, as: UTF8.self))
            if silent { throw LampFault.noAnswer }
            let q = try XCTUnwrap(try JSONSerialization.jsonObject(with: question) as? [String: Any])
            XCTAssertEqual(q["method"] as? String, method)
            var result: [String: Any]
            switch method {
            case "getPilot":
                result = state
                result["mac"] = mac
                result["sceneId"] = 0
            case "getSystemConfig": result = ["mac": mac, "moduleName": module, "fwVersion": "1.38.0"]
            default:
                let p = try XCTUnwrap(q["params"] as? [String: Any])
                if p["temp"] != nil { ["r", "g", "b"].forEach { state[$0] = nil } }
                if p["r"] != nil { state["temp"] = nil }
                state.merge(p) { _, new in new }
                result = ["success": true]
            }
            let reply = try JSONSerialization.data(withJSONObject: ["method": method, "env": "pro", "result": result])
            return try XCTUnwrap(try JSONDecoder().decode(BulbAnswer.self, from: reply).result)
        }
    }

    private func ask(_ bulb: FlowBulb, _ what: String, _ c: LampCommand? = nil) async throws -> LampReport {
        var m = c.map { LampLink.pack($0) } ?? [:]
        m[LampLink.ask] = what
        m[LampLink.until] = Date().timeIntervalSince1970 + 5
        return try LampLink.report(try carried(await bulb.answer(try carried(m))))
    }

    func testOnlyTheUsersLampIsSwitched() async throws {
        let wiz = Wiz(), bulb = FlowBulb(line: { q, m, _ in try wiz.answer(q, m) }, memory: empty())
        func refused(_ why: String) async throws {
            for (what, c) in [(LampLink.read, nil), (LampLink.set, LampCommand(on: false))] as [(String, LampCommand?)] {
                do {
                    _ = try await ask(bulb, what, c)
                    XCTFail(why)
                } catch { XCTAssertEqual(error as? LampFault, .notMine, why) }
            }
        }
        try await refused("nobody has said that it is theirs")
        XCTAssertEqual(wiz.asked, [], "not even a question")

        let owner = try await bulb.introduce(until: .distantFuture)
        XCTAssertEqual(owner, BulbOwner(mac: "aa0000000001", module: "ESP24_SHRGB_01"))
        bulb.owner = owner
        wiz.mac = "bb0000000002"
        wiz.asked = []
        try await refused("another lamp at the same address")
        XCTAssertEqual(wiz.asked.filter { $0.contains("setPilot") }, [])
        XCTAssertEqual(wiz.state["state"] as? Bool, true)

        wiz.mac = owner.mac
        let report = try await ask(bulb, LampLink.set, LampCommand(on: false))
        XCTAssertEqual(report.state.on, false)
        XCTAssertEqual(wiz.state["state"] as? Bool, false)
    }

    func testWatchAsksIPhoneAnswers() async throws {
        let wiz = Wiz(), bulb = FlowBulb(line: { q, m, _ in try wiz.answer(q, m) }, memory: empty())
        bulb.owner = BulbOwner(mac: wiz.mac, module: wiz.module)
        var r = try await ask(bulb, LampLink.read)
        XCTAssertEqual(r, LampReport(state: LampState(on: true, level: 40, tint: .white(2700)), skills: all, presets: LampPreset.start))
        r = try await ask(bulb, LampLink.set, LampCommand(on: true, level: 70, tint: .colour(hue: 240, saturation: 100)))
        XCTAssertEqual(r.state, LampState(on: true, level: 70, tint: .colour(hue: 240, saturation: 100)))
        r = try await ask(bulb, LampLink.read)
        XCTAssertEqual(r.state, LampState(on: true, level: 70, tint: .colour(hue: 240, saturation: 100)), "the lamp says the same")

        wiz.silent = true
        do {
            _ = try await ask(bulb, LampLink.set, LampCommand(on: false))
            XCTFail("no answer")
        } catch { XCTAssertEqual(error as? LampFault, .noAnswer) }
        let nothing = await bulb.answer(["from": 3])
        XCTAssertEqual(nothing["fault"] as? String, "noAnswer", "something else is not a command")
    }

    func testQuestions() {
        func text(_ c: LampCommand) -> String { String(decoding: FlowBulb.question(c), as: UTF8.self) }
        XCTAssertEqual(text(LampCommand(on: false)), #"{"method":"setPilot","params":{"state":false}}"#)
        XCTAssertEqual(text(LampCommand(on: true, level: 60)), #"{"method":"setPilot","params":{"dimming":60,"state":true}}"#)
        XCTAssertEqual(text(LampCommand(on: true, tint: .white(2700))), #"{"method":"setPilot","params":{"state":true,"temp":2700}}"#)
        XCTAssertEqual(text(LampCommand(on: true, level: 10, tint: .colour(hue: 0, saturation: 100))),
                       #"{"method":"setPilot","params":{"b":0,"dimming":10,"g":0,"r":255,"state":true}}"#)
    }

    func testKindsOfLamps() {
        XCTAssertEqual(BulbOwner(mac: "", module: "ESP01_SHRGB1C_31").skills, all)
        XCTAssertEqual(BulbOwner(mac: "", module: "ESP56_SHTW3_01").skills, LampSkills(level: true, white: 2700...6500))
        XCTAssertEqual(BulbOwner(mac: "", module: "ESP06_SHDW9_01").skills, LampSkills(level: true))
        XCTAssertEqual(BulbOwner(mac: "", module: "ESP10_SOCKET_06").skills, LampSkills(), "a plug is only on or off")
    }
}
