import XCTest
@testable import Sage

final class WakePlanTests: XCTestCase {
    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }()

    private func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))!
    }

    func testNightRunsFromEveningToLatestWake() {
        let p = WakePlan()
        let evening = p.night(at: at(29, 22), calendar: cal)
        XCTAssertEqual(evening.latest, at(30, 6, 30))
        XCTAssertEqual(evening.arm, at(29, 20))
        let morning = p.night(at: at(30, 5), calendar: cal)
        XCTAssertEqual(morning.latest, at(30, 6, 30))
        XCTAssertEqual(morning.arm, at(29, 20))
        // after the latest wake: the next night
        let december1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 6, minute: 30))!
        XCTAssertEqual(p.night(at: at(30, 7), calendar: cal).latest, december1)
    }

    func testWakeAfterFourCyclesButNeverAfterLatest() {
        let p = WakePlan()           // 4 cycles, window 30 min
        let latest = at(30, 6, 30)
        let early = p.wake(onset: at(29, 23), latest: latest, cycle: 90)
        XCTAssertEqual(early.closes, at(30, 5))              // 23:00 + 6 h
        XCTAssertEqual(early.opens, at(30, 4, 30))
        let late = p.wake(onset: at(30, 1), latest: latest, cycle: 100)
        XCTAssertEqual(late.closes, latest)                  // 01:00 + 6 h 40 would be 07:40
        XCTAssertEqual(late.opens, at(30, 6))
        let none = p.wake(onset: nil, latest: latest, cycle: 90)
        XCTAssertEqual(none.closes, latest)
        XCTAssertEqual(none.opens, at(30, 6))
    }

    func testSunriseClimbsSlowlyThenToFull() {
        let p = WakePlan()           // 30 min
        let closes = at(30, 6, 30)
        XCTAssertNil(p.light(at: at(30, 5, 59), closes: closes))
        let first = p.light(at: at(30, 6), closes: closes)!
        XCTAssertEqual(first.level, 10)
        XCTAssertEqual(first.kelvin, 2200)
        let half = p.light(at: at(30, 6, 15), closes: closes)!
        XCTAssertEqual(half.level, 33)                       // 10 + 90 × 0.25: slow at first
        XCTAssertEqual(half.kelvin, 3200)
        let end = p.light(at: closes, closes: closes)!
        XCTAssertEqual(end.level, 100)
        XCTAssertEqual(end.kelvin, 4200)
        XCTAssertNil(p.light(at: at(30, 6, 31), closes: closes))
    }

    func testCycleLengthFromAppleStages() {
        // two nights; each: asleep at 0, REM periods ending at 100, 200 and 290 min
        var stages: [(start: Double, end: Double, stage: String)] = []
        for night in 0..<2 {
            let t0 = Double(night) * 86_400
            stages.append((t0, t0 + 90 * 60, "core"))
            stages.append((t0 + 90 * 60, t0 + 100 * 60, "rem"))
            stages.append((t0 + 100 * 60, t0 + 190 * 60, "core"))
            stages.append((t0 + 190 * 60, t0 + 200 * 60, "rem"))
            stages.append((t0 + 200 * 60, t0 + 280 * 60, "deep"))
            stages.append((t0 + 280 * 60, t0 + 290 * 60, "rem"))
            stages.append((t0 + 290 * 60, t0 + 291 * 60, "rem"))    // a short REM bout right after: same period
        }
        let m = WakePlan.cycleMinutes(stages: stages)
        XCTAssertEqual(m, 100)                               // cycles 100, 100, 91 per night -> median 100
        XCTAssertNil(WakePlan.cycleMinutes(stages: Array(stages.prefix(4))))
    }

    func testPlanTravelsAsData() {
        var p = WakePlan()
        p.cycles = 5; p.latest = 420; p.cycleMinutes = 95
        XCTAssertEqual(WakePlan.decode(p.data), p)
    }

    // MARK: the live detectors (ported from main)

    private func second(_ t: Double, moving: Bool) -> MotionSecond {
        MotionSecond(t: t, sd: moving ? 0.08 : 0.004, gx: 0, gy: 0, gz: -1)
    }

    func testOnsetFoundWhenStillAndDatedBack() {
        var d = OnsetDetector()
        var found: Double?
        // 20 min awake and moving, then 40 min still
        for s in 0..<(60 * 60) {
            let moving = s < 20 * 60 && s % 10 < 4
            if let o = d.add(second(Double(s), moving: moving)) { found = found ?? o }
        }
        XCTAssertNotNil(found)
        XCTAssertEqual(found!, 20 * 60, accuracy: 4 * 60)
    }

    func testWakeRuleStirringOnlyInsideWindow() {
        var r = WakeRule(onset: 0, opens: 1000, closes: 2000)
        // stirring before the window: nothing
        for t in 900..<905 { XCTAssertNil(r.second(second(Double(t), moving: true))) }
        // still into the window
        for t in 905..<1100 { XCTAssertNil(r.second(second(Double(t), moving: false))) }
        // stirring inside it: wake
        var reason: WakeRule.Reason?
        for t in 1100..<1110 { reason = reason ?? r.second(second(Double(t), moving: true)) }
        XCTAssertEqual(reason, .stirring)
        // no stirring at all: the latest
        var q = WakeRule(onset: 0, opens: 1000, closes: 2000)
        var last: WakeRule.Reason?
        for t in 1000...2000 { last = last ?? q.second(second(Double(t), moving: false)) }
        XCTAssertEqual(last, .latest)
    }
}

final class WakeExtrasTests: XCTestCase {
    func testEveryPatternIsPlayable() {
        XCTAssertGreaterThanOrEqual(AlarmPattern.all.count, 10)
        XCTAssertEqual(Set(AlarmPattern.all.map(\.id)).count, AlarmPattern.all.count)
        for p in AlarmPattern.all {
            XCTAssertFalse(p.phases.isEmpty, p.id)
            XCTAssertEqual(p.phases.last?.until, .infinity, p.id)
            XCTAssertEqual(p.phases.map(\.until), p.phases.map(\.until).sorted(), p.id)
            for ph in p.phases {
                XCTAssertGreaterThan(ph.gap, 0.3, p.id)
                XCTAssertFalse(ph.taps.isEmpty, p.id)
                XCTAssertLessThan(ph.taps.keys.max() ?? 0, ph.gap, "\(p.id): a burst must end before the next")
            }
        }
        XCTAssertEqual(AlarmPattern.named("nope"), AlarmPattern.standard)
        XCTAssertEqual(AlarmPattern.named("gentle").phase(at: 45).taps[0], .up)
        XCTAssertEqual(AlarmPattern.named("gentle").phase(at: 999).taps[0], .notification)
    }

    func testOldSavedPlanKeepsItsValues() throws {
        let old = #"{"enabled":true,"cycles":5,"latest":420,"window":20,"sunrise":25,"armFrom":1200,"vibrate":false,"ringMinutes":3}"#
        let p = try XCTUnwrap(WakePlan.decode(Data(old.utf8)))
        XCTAssertEqual(p.cycles, 5)
        XCTAssertEqual(p.latest, 420)
        XCTAssertFalse(p.vibrate)
        XCTAssertEqual(p.pattern, AlarmPattern.standard.id)     // new fields: defaults
        XCTAssertTrue(p.naps)
        XCTAssertEqual(p.napEarliest, 70)
    }

    func testNapTimesAndWindow() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Zurich")!
        let d = { (h: Int, m: Int) in cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: h, minute: m))! }
        var p = WakePlan()
        XCTAssertTrue(p.napTime(d(14, 0), calendar: cal))
        XCTAssertFalse(p.napTime(d(8, 59), calendar: cal))
        XCTAssertFalse(p.napTime(d(20, 0), calendar: cal))          // the night watch takes over
        p.naps = false
        XCTAssertFalse(p.napTime(d(14, 0), calendar: cal))
        let w = WakePlan().napWindow(onset: d(14, 0))
        XCTAssertEqual(w.opens, d(15, 10))
        XCTAssertEqual(w.closes, d(15, 40))
        p.napEarliest = 95; p.napLatest = 90                       // never narrower than 10 min
        XCTAssertEqual(p.napWindow(onset: d(14, 0)).closes, d(15, 45))
    }
}
