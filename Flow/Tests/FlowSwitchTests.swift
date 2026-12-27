import XCTest
@testable import SageFlow

/// The way over the internet, with a pretended switch: no request leaves this machine. Also runs on Linux (Perf/quick_linux.sh).
final class FlowSwitchTests: XCTestCase {
    private final class Switch {
        var asked: [String] = [], status = 200, state = "{}", told = "{}"
        /// one answer after the other instead
        var answers: [(Int, String)] = []
        /// the time here, and how long was waited each time
        var clock = 1_800_000_000.25, waited: [Double] = []

        func way(_ key: SwitchKey? = SwitchKey(host: "switch.example", key: "secret")) -> FlowSwitchWay {
            FlowSwitchWay(line: { _, path, body, _ in
                self.asked.append(path + (body.map { " " + String(decoding: $0, as: UTF8.self) } ?? ""))
                if !self.answers.isEmpty {
                    let a = self.answers.removeFirst()
                    return (a.0, Data(a.1.utf8))
                }
                return (self.status, Data((path == "state" ? self.state : self.told).utf8))
            }, key: { key }, palette: [.white(2700), .colour(hue: 14, saturation: 78)], now: { Date(timeIntervalSince1970: self.clock) },
            pause: {
                self.waited.append(($0 * 100).rounded() / 100)
                self.clock += $0
            })
        }
    }

    private struct Fixed: LampWay {
        var result: Result<LampReport, LampFault>
        func read(until: Date) async throws -> LampReport { try result.get() }
        func send(_ command: LampCommand, until: Date) async throws -> LampReport { try result.get() }
    }

    private func fault(_ work: () async throws -> LampReport) async -> LampFault? {
        do {
            _ = try await work()
            return nil
        } catch { return error as? LampFault }
    }

    func testCommands() async throws {
        let s = Switch(), way = s.way()
        var r = try await way.send(LampCommand(on: false), until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: false))
        s.told = #"{"light":{"on":true,"brightness":35},"told":true}"#
        r = try await way.send(LampCommand(on: true), until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: true, level: 35), "on again as bright as before")
        r = try await way.send(LampCommand(on: true, level: 43), until: .distantFuture)
        XCTAssertEqual(r.state.level, 45, "the step it really gets")
        r = try await way.send(LampCommand(on: true, level: 12, tint: .colour(hue: 14, saturation: 78)), until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: true, level: 10, tint: .colour(hue: 14, saturation: 78)))
        XCTAssertFalse(r.proven, "only passed on")
        XCTAssertEqual(s.asked, [#"do {"at":1800000000250,"id":"light","on":false}"#, #"do {"at":1800000000250,"id":"light","on":true}"#,
                                 #"do {"at":1800000000250,"id":"light","level":45}"#,
                                 #"do {"at":1800000000250,"id":"color","level":2}"#, #"do {"at":1800000000250,"id":"light","level":10}"#])
        s.asked = []
        r = try await way.send(LampCommand(on: true, tint: .white(2700), colourOnly: true), until: .distantFuture)
        XCTAssertEqual(s.asked, [#"do {"at":1800000000250,"id":"color","level":1}"#], "only what was touched")
        XCTAssertEqual(r.state, LampState(on: true, tint: .white(2700)), "it says nothing about the brightness")
        s.asked = []
        let unknown = await fault { try await way.send(LampCommand(on: true, tint: .white(3000)), until: .distantFuture) }
        XCTAssertNotNil(unknown)
        XCTAssertEqual(s.asked, [], "a colour the switch does not know is not sent")
    }

    func testReadsTheNewer() async throws {
        let s = Switch(), way = s.way()
        var r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state, LampState(), "never used: unknown")
        XCTAssertEqual(s.asked, ["state"])
        XCTAssertEqual(r.skills?.can(.white(2700)), true)
        XCTAssertEqual(r.skills?.can(.white(4000)), false)

        func now(_ ms: Int, light: String, seen: String, color: Int = 0) -> String {
            #"{"now":\#(1_800_000_000_000 + ms),"light":{\#(light)},"seen":{\#(seen)},"color":{"on":false,"brightness":0,"at":1,"last":\#(color)}}"#
        }
        let on = #""on":true,"brightness":60,"at":1800000000000"#
        // told a moment ago: what the lamp said before that is old
        s.state = now(2000, light: on, seen: #""on":false,"brightness":0,"at":1700000000000"#, color: 2)
        r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: true, level: 60, tint: .colour(hue: 14, saturation: 78)))
        XCTAssertFalse(r.proven)
        // the lamp has said something since: off, and as bright as before when it is switched on
        s.state = now(9000, light: on, seen: #""on":false,"brightness":0,"at":1800000001000"#)
        r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: false, level: 60))
        XCTAssertTrue(r.proven)
        // only the lamp itself has said something
        s.state = now(60000, light: #""on":false,"brightness":0,"at":0"#, seen: #""on":true,"brightness":35,"at":1700000000000"#)
        r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: true, level: 35))
        // nobody has ever heard the lamp itself
        s.state = now(60000, light: on, seen: #""on":false,"brightness":0,"at":0"#)
        r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: true, level: 60))
        XCTAssertTrue(r.proven, "nothing to wait for")
        // it had time enough and did not do it, without power for example
        let off = #""on":false,"brightness":0,"at":1700000000000"#
        s.state = now(8000, light: on, seen: off)
        r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: false, level: 60))
        XCTAssertTrue(r.proven)
        // off once more, and it is off: the lamp has nothing new to say
        s.state = now(1000, light: #""on":false,"brightness":0,"at":1800000000000"#, seen: off)
        r = try await way.read(until: .distantFuture)
        XCTAssertEqual(r.state.on, false)
        XCTAssertTrue(r.proven)
    }

    /// some seconds later the lamp says what it did: asked until it fits, a few times at most
    func testAsksWhatTheLampDid() async throws {
        let wish = LampState(on: true, level: 60, tint: .white(2700))
        /// told 60 % at 5000; `now` and what the lamp says about itself
        func seen(_ now: Int, _ on: Bool, _ level: Int, _ at: Int) -> (Int, String) {
            (200, #"{"now":\#(now),"light":{"on":true,"brightness":60,"at":5000},"seen":{"on":\#(on),"brightness":\#(level),"at":\#(at)}}"#)
        }
        func asked(_ answers: [(Int, String)], _ wish: LampState) async -> (LampReport?, [Double], Int) {
            let s = Switch()
            s.answers = answers
            let r = await s.way().check(wish)
            return (r, s.waited, s.asked.count)
        }
        var (r, waited, n) = await asked([seen(8300, true, 60, 8000)], wish)
        XCTAssertEqual(r?.state, LampState(on: true, level: 60))
        XCTAssertEqual(waited, [3])
        XCTAssertEqual(n, 1)
        // it says "on" first and how bright a moment later
        (r, waited, n) = await asked([seen(8300, false, 0, 1000), seen(10_300, true, 30, 10_000), seen(11_500, true, 60, 11_000)], wish)
        XCTAssertEqual(r?.state, LampState(on: true, level: 60))
        XCTAssertEqual(waited, [3, 2, 1.2])
        XCTAssertEqual(n, 3)
        // it does not do it: after the last question that is what counts
        (r, waited, n) = await asked([8300, 10_300, 11_500, 12_800].map { seen($0, false, 0, 1000) }, wish)
        XCTAssertEqual(r?.state, LampState(on: false, level: 60))
        XCTAssertEqual(waited, [3, 2, 1.2, 1.3])
        XCTAssertEqual(n, 4)
        // it was like that before: nothing new to say, and no error
        (r, _, n) = await asked([seen(8300, true, 60, 1000)], wish)
        XCTAssertEqual(r?.state, LampState(on: true, level: 60))
        XCTAssertEqual(n, 1)
        // nobody knows
        (r, _, n) = await asked(Array(repeating: (502, ""), count: 4), wish)
        XCTAssertNil(r)
        XCTAssertEqual(n, 4, "not again and again")
        let s = Switch()
        r = await s.way(nil).check(wish)
        XCTAssertNil(r)
        XCTAssertEqual(s.asked, [])
    }

    /// somebody else was faster, the window on the PC for example: no error, what they want is shown
    func testOvertaken() async throws {
        let s = Switch(), way = s.way()
        s.answers = [(409, #"{"error":"overtaken"}"#),
                     (200, #"{"now":9000,"light":{"on":true,"brightness":30,"at":8000},"seen":{"on":false,"brightness":0,"at":1000},"color":{"on":false,"brightness":0,"last":2}}"#)]
        let r = try await way.send(LampCommand(on: false), until: .distantFuture)
        XCTAssertEqual(r.state, LampState(on: true, level: 30, tint: .colour(hue: 14, saturation: 78)))
        XCTAssertFalse(r.proven, "the lamp has not done it yet")
        XCTAssertEqual(s.asked, [#"do {"at":1800000000250,"id":"light","on":false}"#, "state"])
    }

    /// the clock of the watch is wrong: once more with the time of the switch
    func testWrongClock() async throws {
        let s = Switch(), way = s.way()
        s.answers = [(409, #"{"error":"late","now":1800003600000}"#), (200, "{}")]
        _ = try await way.send(LampCommand(on: false), until: .distantFuture)
        XCTAssertEqual(s.asked, [#"do {"at":1800000000250,"id":"light","on":false}"#, #"do {"at":1800003600000,"id":"light","on":false}"#])
        s.asked = []
        s.answers = Array(repeating: (409, #"{"error":"late","now":1800003600000}"#), count: 3)
        let f = await fault { try await way.send(LampCommand(on: false), until: .distantFuture) }
        XCTAssertEqual(f, .late)
        XCTAssertEqual(s.asked.count, 2, "not again and again")
    }

    /// what the camera hands over: only the user's own form, https and nothing else
    func testScan() throws {
        func key(_ s: String) throws -> SwitchKey? { SwitchKey(try XCTUnwrap(URL(string: s))) }
        XCTAssertEqual(try key("sageflow://switch?host=Sage.Example.dev&key=abcDEF-123_456~7890"), SwitchKey(host: "sage.example.dev", key: "abcDEF-123_456~7890"))
        for bad in ["https://switch?host=a.dev&key=abcDEF1234567890", "sageflow://other?host=a.dev&key=abcDEF1234567890", "sageflow://switch?host=a.dev&key=short",
                    "sageflow://switch?host=a.dev", "sageflow://switch?host=a.dev:81&key=abcDEF1234567890", "sageflow://switch?host=a.dev/x&key=abcDEF1234567890",
                    "sageflow://switch?host=me@a.dev&key=abcDEF1234567890", "sageflow://switch?host=192.168.0.1&key=abcDEF1234567890",
                    "sageflow://switch?host=localhost&key=abcDEF1234567890", "sageflow://switch?host=a.dev&key=abcDEF1234567890&key=x"] {
            XCTAssertNil(try key(bad), bad)
        }
    }

    func testFaults() async {
        let s = Switch()
        for (status, expected) in [(401, LampFault.wrongKey), (409, .late), (429, .tooMany), (502, .notPassed), (302, .notPassed), (400, .notPassed)] {
            s.status = status
            let sent = await fault { try await s.way().send(LampCommand(on: false), until: .distantFuture) }, read = await fault { try await s.way().read(until: .distantFuture) }
            XCTAssertEqual(sent, expected)
            XCTAssertEqual(read, expected)
        }
        s.asked = []
        let none = await fault { try await s.way(nil).send(LampCommand(on: false), until: .distantFuture) }
        XCTAssertEqual(none, .noSwitch)
        XCTAssertEqual(s.asked, [])
    }

    func testSecondWay() async throws {
        let skills = LampSkills(level: true), good = Fixed(result: .success(LampReport(state: LampState(on: true), skills: skills)))
        func bad(_ f: LampFault) -> Fixed { Fixed(result: .failure(f)) }
        var r = try await LampRoute(first: good, second: bad(.noPhone)).read(until: .distantFuture)
        XCTAssertEqual(r.skills, skills)
        r = try await LampRoute(first: bad(.noSwitch), second: good).read(until: .distantFuture)
        XCTAssertEqual(r.skills, skills)
        r = try await LampRoute(first: bad(.noInternet), second: good).send(LampCommand(on: true), until: .distantFuture)
        XCTAssertEqual(r.state.on, true)
        XCTAssertNil(r.skills, "the colours of the first way stay")
        let both = await fault { try await LampRoute(first: bad(.noInternet), second: bad(.noPhone)).read(until: .distantFuture) }
        XCTAssertEqual(both, .noInternet)
        let notSetUp = await fault { try await LampRoute(first: bad(.noSwitch), second: bad(.noPhone)).read(until: .distantFuture) }
        XCTAssertEqual(notSetUp, .noPhone)
        // the iPhone hands over the key while it is asked
        final class Handed: LampWay {
            var key = false
            func read(until: Date) async throws -> LampReport {
                if key { return LampReport(state: LampState(on: true, level: 5)) }
                key = true
                throw LampFault.noSwitch
            }
            func send(_ command: LampCommand, until: Date) async throws -> LampReport { try await read(until: until) }
        }
        r = try await LampRoute(first: Handed(), second: bad(.noAnswer)).read(until: .distantFuture)
        XCTAssertEqual(r.state.level, 5)
        // too late for another way
        let late = await fault { try await LampRoute(first: bad(.noAnswer), second: good).read(until: Date().addingTimeInterval(0.5)) }
        XCTAssertEqual(late, .noAnswer)
        let tooLate = await fault { try await LampRoute(first: bad(.late), second: good).send(LampCommand(on: true), until: .distantFuture) }
        XCTAssertEqual(tooLate, .late, "not once more on the other way")
    }
}
