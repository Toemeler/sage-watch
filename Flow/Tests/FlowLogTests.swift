import XCTest
@testable import SageFlow

/// The battery log. Only Foundation, so these tests also run on Linux (Perf/log_linux.sh).
final class FlowLogTests: XCTestCase {
    private var folder: URL!
    private var place: URL { folder.appendingPathComponent("log.csv") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    // MARK: made-up logs

    /// builds a log line by line, with the right numbers and times
    private struct Story {
        var entries: [FlowEntry] = []
        var time = 1_700_000_000, level = 90.0

        mutating func add(_ event: FlowEntry.Event, awake: Double = 0, still: Double = 0, hidden: Double = 0, gone: Double = 0,
                          uses: Double = 0, charging: Bool = false, workout: Bool = true) {
            time += Int(awake + still + hidden + gone)
            level -= uses
            var e = FlowEntry()
            e.number = entries.count + 1
            e.time = time
            e.event = event
            e.battery = level
            e.charging = charging
            (e.awake, e.still, e.hidden) = (awake, still, hidden)
            e.processor = 0.5
            e.workout = workout
            e.build = 7
            entries.append(e)
        }
    }

    // MARK: lines

    func testLine() throws {
        var e = FlowEntry()
        e.number = 12
        e.time = 1_700_000_123
        e.event = .still
        e.battery = 87
        e.charging = true
        e.awake = 12.34
        e.still = 300
        e.processor = 1.234
        e.pictures = 370
        e.memory = 27
        e.workout = true
        e.build = 41
        XCTAssertEqual(e.line, "12,1700000123,still,87.0,1,12.3,300.0,0.0,1.234,370,27,1,41")
        let back = try XCTUnwrap(FlowEntry(line: e.line))
        XCTAssertEqual(back.line, e.line)
        XCTAssertEqual(FlowEntry.columns.split(separator: ",").count, 13)
        e.battery = nil
        XCTAssertNil(try XCTUnwrap(FlowEntry(line: e.line)).battery)
    }

    func testWrongLines() {
        let good = "12,1700000123,still,87.0,1,12.3,300.0,0.0,1.234,370,27,1,41"
        XCTAssertNotNil(FlowEntry(line: good))
        for bad in ["", "#", "12,1700000123,still,87.0,1,12.3", good + ",1", good.replacingOccurrences(of: "still", with: "stil"),
                    good.replacingOccurrences(of: "87.0", with: "187.0"), good.replacingOccurrences(of: "12.3", with: "-12.3"),
                    good.replacingOccurrences(of: "1700000123", with: "17"), good.replacingOccurrences(of: "300.0", with: "nan"),
                    good.replacingOccurrences(of: "370", with: "\u{FFFD}70"), FlowLogFile.head] {
            XCTAssertNil(FlowEntry(line: bad), bad)
        }
    }

    // MARK: sums

    func testSums() throws {
        var s = Story()
        s.add(.start)
        // 6 hours: 54 minutes always-on with 3 %, 6 minutes awake with 1 %
        for _ in 0..<6 {
            for i in 0..<9 { s.add(.tick, still: 360, uses: i % 3 == 0 ? 1 : 0) }
            s.add(.awake)
            s.add(.still, awake: 360, uses: 1)
        }
        let sum = FlowSummary(s.entries)
        XCTAssertEqual(sum.still.hours, 5.4, accuracy: 0.001)
        XCTAssertEqual(sum.awake.hours, 0.6, accuracy: 0.001)
        XCTAssertEqual(sum.still.percent, 18, accuracy: 0.001)
        XCTAssertEqual(sum.awake.percent, 6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(sum.front.perHour), 4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(sum.awake.estimate), 10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(sum.still.estimate), 18 / 5.4, accuracy: 0.001)
        XCTAssertEqual(sum.without, FlowSummary.Use())
        XCTAssertEqual(sum.background, FlowSummary.Use())
        XCTAssertEqual(sum.charged, 0)
        XCTAssertEqual(sum.processor, Double(s.entries.count - 1) * 0.5, accuracy: 0.001)
    }

    func testTooLittleSaysNothing() {
        XCTAssertNil(FlowSummary([]).front.perHour)
        XCTAssertNil(FlowSummary([]).last)
        var s = Story()
        s.add(.start)
        XCTAssertNil(FlowSummary(s.entries).front.perHour)
        s.add(.tick, still: 1800, uses: 4)
        XCTAssertNil(FlowSummary(s.entries).front.perHour, "half an hour is too short")
        s.add(.tick, still: 7200, uses: 0)
        XCTAssertNotNil(FlowSummary(s.entries).front.perHour)
        XCTAssertNil(FlowSummary(s.entries).still.estimate, "one step of the level is not enough")
    }

    func testLevelGoesUpByOneOnTheScreen() {
        var s = Story()
        s.add(.start)
        for uses in [1.0, -1, 1, 1, 1, 1] { s.add(.tick, still: 900, uses: uses) }
        let sum = FlowSummary(s.entries)
        XCTAssertEqual(sum.still.percent, 4, accuracy: 0.001)
        XCTAssertEqual(sum.charged, 0)
    }

    func testChargingDoesNotCount() {
        var s = Story()
        s.add(.start)
        s.add(.tick, still: 3600, uses: 5)
        s.add(.tick, still: 60, charging: true)              // put on the charger
        s.add(.tick, still: 3600, uses: -30, charging: true)
        s.add(.tick, still: 60)                              // taken off
        s.add(.tick, still: 3600, uses: 5)
        let sum = FlowSummary(s.entries)
        XCTAssertEqual(sum.front.hours, 2, accuracy: 0.001)
        XCTAssertEqual(sum.front.percent, 10, accuracy: 0.001)
        XCTAssertEqual(sum.charged, 3720 / 3600, accuracy: 0.001)
    }

    func testChargedWhileTheAppWasNotRunning() {
        var s = Story()
        s.level = 40
        s.add(.start)
        s.add(.away, awake: 60)
        s.add(.start, gone: 6 * 3600, uses: -50)
        let sum = FlowSummary(s.entries)
        XCTAssertEqual(sum.without, FlowSummary.Use())
        XCTAssertEqual(sum.charged, 6, accuracy: 0.001)
    }

    // MARK: start, hidden, gaps

    func testWithoutTheApp() throws {
        var s = Story()
        s.add(.start)
        s.add(.away, awake: 3600, uses: 6)
        s.add(.start, awake: 3, gone: 5 * 3600, uses: 20)     // the first line can come some seconds after the start
        s.add(.tick, still: 3600, uses: 6)
        let sum = FlowSummary(s.entries)
        XCTAssertEqual(sum.without.hours, 5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(sum.without.perHour), 4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(sum.front.perHour), 6, accuracy: 0.001)
    }

    /// started unseen by the system, opened hours later
    func testStartedInTheBackground() {
        var s = Story()
        s.add(.start)
        s.add(.start, hidden: 4 * 3600, gone: 3600, uses: 10, workout: false)
        XCTAssertEqual(FlowSummary(s.entries).without.hours, 5, accuracy: 0.001)
    }

    func testShortBreakSaysNothing() {
        var s = Story()
        s.add(.start)
        s.add(.start, gone: 300, uses: 1)
        XCTAssertEqual(FlowSummary(s.entries).without, FlowSummary.Use())
    }

    /// after a press on the crown the workout session goes on: that is not the watch without Sage Flow
    func testHiddenWithAndWithoutWorkout() {
        var s = Story()
        s.add(.start)
        s.add(.away, awake: 10)
        s.add(.tick, hidden: 7200, uses: 10)
        s.add(.front, hidden: 3600, uses: 5)
        s.add(.away, awake: 10, workout: false)
        s.add(.front, hidden: 7200, uses: 6, workout: false)
        let sum = FlowSummary(s.entries)
        XCTAssertEqual(sum.background.hours, 3, accuracy: 0.001)
        XCTAssertEqual(sum.background.percent, 15, accuracy: 0.001)
        XCTAssertEqual(sum.without.hours, 2, accuracy: 0.001)
        XCTAssertEqual(sum.without.percent, 6, accuracy: 0.001)
    }

    func testMissingLinesAndAChangedClock() {
        var s = Story()
        s.add(.start)
        for _ in 0..<4 { s.add(.tick, still: 3600, uses: 5) }
        var gap = s.entries
        gap.remove(at: 2)
        XCTAssertEqual(FlowSummary(gap).still.hours, 2, accuracy: 0.001, "the hour after the missing line is not counted either")
        for change in [7200, -7200] {
            var moved = s.entries
            for i in 3..<moved.count { moved[i].time += change }
            XCTAssertEqual(FlowSummary(moved).still.hours, 3, accuracy: 0.001)
        }
    }

    func testUnknownLevel() {
        var s = Story()
        s.add(.start)
        for _ in 0..<4 { s.add(.tick, still: 3600, uses: 5) }
        s.entries[2].battery = nil
        XCTAssertEqual(FlowSummary(s.entries).still.hours, 2, accuracy: 0.001)
    }

    func testLastDays() {
        var s = Story()
        s.add(.start)
        for _ in 0..<10 { s.add(.tick, still: 86400, uses: 1) }
        XCTAssertEqual(FlowSummary(s.entries, days: 7).still.hours, 7 * 24, accuracy: 0.001)
    }

    // MARK: file

    func testFileGoesOnAfterARestart() {
        let one = FlowLogFile(url: place, limit: 100_000)
        var s = Story()
        for _ in 0..<3 { s.add(.tick, still: 60) }
        s.entries.forEach(one.append)
        XCTAssertEqual(one.entries().map(\.number), [1, 2, 3])
        let two = FlowLogFile(url: place, limit: 100_000)
        s.entries.forEach(two.append)
        XCTAssertEqual(two.entries().map(\.number), [1, 2, 3, 4, 5, 6])
    }

    func testSizeLimit() throws {
        let limit = 5000
        let file = FlowLogFile(url: place, limit: limit)
        var s = Story()
        for _ in 0..<1000 { s.add(.tick, still: 60) }
        for (i, e) in s.entries.enumerated() {
            file.append(e)
            if i % 50 == 0 { XCTAssertLessThanOrEqual(try size(file), limit) }
        }
        let kept = file.entries()
        XCTAssertLessThanOrEqual(try size(file), limit)
        XCTAssertGreaterThan(try size(file), limit / 3)
        XCTAssertEqual(kept.last?.number, 1000)
        XCTAssertEqual(kept.map(\.number), Array((1001 - kept.count)...1000), "the newest stay, without a hole")
        XCTAssertTrue(try String(contentsOf: place, encoding: .utf8).hasPrefix(FlowLogFile.head))
    }

    private func size(_ file: FlowLogFile) throws -> Int {
        _ = file.entries()      // waits until everything is written
        return try Data(contentsOf: file.url).count
    }

    func testDamagedFile() throws {
        var s = Story()
        for _ in 0..<5 { s.add(.tick, still: 60) }
        var text = FlowLogFile.text(Array(s.entries.prefix(3)))
        text += Data([0xFF, 0x00, 0xC3, 0x28, 0x0A])                    // rubbish
        text += Data((s.entries[3].line + "\n").utf8)
        text += Data(s.entries[4].line.utf8.prefix(20))                 // the app was ended while it wrote
        try text.write(to: place)
        let file = FlowLogFile(url: place, limit: 100_000)
        XCTAssertEqual(file.entries().map(\.number), [1, 2, 3, 4])
        file.append(s.entries[0])
        XCTAssertEqual(file.entries().map(\.number), [1, 2, 3, 4, 5], "the new line does not stick to the half one")
    }

    func testOnlyRubbish() throws {
        try Data((0..<20_000).map { UInt8(truncatingIfNeeded: $0 &* 7919 >> 3) }).write(to: place)
        let file = FlowLogFile(url: place, limit: 10_000)
        XCTAssertEqual(file.entries(), [])
        var s = Story()
        for _ in 0..<3 { s.add(.tick, still: 60) }
        s.entries.forEach(file.append)
        XCTAssertEqual(file.entries().map(\.number), [1, 2, 3])
        XCTAssertLessThanOrEqual(try size(file), 10_000)
    }

    func testNoPlaceToWrite() {
        let file = FlowLogFile(url: URL(fileURLWithPath: "/dev/null/nowhere/log.csv"), limit: 1000)
        file.append(FlowEntry())
        XCTAssertEqual(file.entries(), [])
        XCTAssertEqual(file.merge([]), [])
    }

    func testMergeInAnyOrder() {
        var s = Story()
        s.add(.start)
        for _ in 0..<9 { s.add(.tick, still: 60, uses: 1) }
        let file = FlowLogFile(url: place, limit: 100_000)
        file.merge(Array(s.entries[4..<8]))
        file.merge(Array(s.entries[0..<6]))
        file.merge(Array(s.entries[4..<8]))
        file.merge(Array(s.entries[7..<10]))
        XCTAssertEqual(file.entries(), s.entries)
        XCTAssertEqual(FlowSummary(file.entries()).still.percent, 9, accuracy: 0.001)
    }

    // MARK: when something is written

    /// a watch whose time and battery the test moves
    private final class Watch {
        var now = 1000.0
        var reading = FlowRecorder.Reading(battery: 80, workout: true)
        let file: FlowLogFile
        private(set) var recorder: FlowRecorder!

        init(_ url: URL) {
            file = FlowLogFile(url: url, limit: 1_000_000)
            recorder = FlowRecorder(file: file, build: 5, clock: { [unowned self] in self.now },
                                    date: { [unowned self] in Date(timeIntervalSince1970: 1_700_000_000 + self.now) }, read: { [unowned self] in self.reading })
        }

        func later(_ seconds: Double) { now += seconds }
        var events: [String] { file.entries().map(\.event.rawValue) }
        var last: FlowEntry { file.entries().last ?? FlowEntry() }
    }

    func testADayOnTheWrist() {
        let w = Watch(place), r = w.recorder!
        w.reading.processor = 0.4
        r.seen(dimmed: false, hidden: false)
        XCTAssertEqual(w.events, ["start"])
        XCTAssertEqual(w.last.processor, 0.4, accuracy: 0.001, "the start itself counts too")
        w.later(10)
        w.reading.processor = 1.4
        w.reading.pictures = 300
        r.seen(dimmed: true, hidden: true)
        XCTAssertEqual(w.last.event, .still)
        XCTAssertEqual(w.last.awake, 10, accuracy: 0.05)
        XCTAssertEqual(w.last.processor, 1, accuracy: 0.001)
        XCTAssertEqual(w.last.pictures, 300)
        // ten minutes of always-on: every five minutes one line, not every minute
        for _ in 0..<10 {
            w.later(60)
            r.minute(dimmed: true)
        }
        XCTAssertEqual(w.events, ["start", "still", "tick", "tick"])
        XCTAssertEqual(w.last.still, 300, accuracy: 0.05)
        XCTAssertEqual(w.last.pictures, 0)
        // unless the battery moves
        w.later(60)
        w.reading.battery = 79
        r.minute(dimmed: true)
        XCTAssertEqual(w.last.still, 60, accuracy: 0.05)
        XCTAssertEqual(w.last.battery, 79)
        w.later(60)
        w.reading.charging = true
        r.minute(dimmed: true)
        XCTAssertEqual(w.last.charging, true)
        r.seen(dimmed: false, hidden: false)
        w.later(5)
        r.seen(dimmed: false, hidden: true)
        XCTAssertEqual(w.last.event, .away)
        XCTAssertEqual(w.last.awake, 5, accuracy: 0.05)
        XCTAssertEqual(w.last.build, 5)
        // the same news twice is no news
        let n = w.events.count
        r.seen(dimmed: false, hidden: true)
        XCTAssertEqual(w.events.count, n)
    }

    /// wrist down with a workout session: the app counts as hidden a moment before the screen dims
    func testAlwaysOnIsNotHidden() {
        let w = Watch(place), r = w.recorder!
        r.seen(dimmed: false, hidden: false)
        w.later(20)
        r.seen(dimmed: false, hidden: true)
        w.later(0.1)
        r.seen(dimmed: true, hidden: true)
        for _ in 0..<60 {
            w.later(60)
            r.minute(dimmed: true)
        }
        // and up again, in the other order
        r.seen(dimmed: false, hidden: true)
        w.later(0.1)
        r.seen(dimmed: false, hidden: false)
        w.later(3)
        r.check()
        let all = w.file.entries()
        XCTAssertEqual(all.map(\.still).reduce(0, +), 3600, accuracy: 2)
        XCTAssertLessThan(all.map(\.hidden).reduce(0, +), 0.5)
        XCTAssertEqual(all.last?.event, .awake)
    }

    /// the crown takes the app away, then the wrist goes down on another face
    func testReallyHidden() {
        let w = Watch(place), r = w.recorder!
        r.seen(dimmed: false, hidden: false)
        w.later(20)
        r.seen(dimmed: false, hidden: true)
        w.later(8)
        r.seen(dimmed: true, hidden: true)
        for _ in 0..<(3600 / 5) {
            w.later(5)
            r.check()
        }
        r.seen(dimmed: false, hidden: false)
        let all = w.file.entries()
        XCTAssertEqual(all.map(\.hidden).reduce(0, +), 3608, accuracy: 2)
        XCTAssertEqual(all.map(\.still).reduce(0, +), 0)
        XCTAssertEqual(all.last?.event, .front)
        XCTAssertLessThanOrEqual(all.count, 10, "hidden: one line in ten minutes")
    }

    /// from always-on straight to another app
    func testGoneOutOfAlwaysOn() {
        let w = Watch(place), r = w.recorder!
        r.seen(dimmed: false, hidden: false)
        w.later(20)
        r.seen(dimmed: true, hidden: true)
        w.later(60)
        r.minute(dimmed: true)
        r.seen(dimmed: false, hidden: true)
        w.later(5)
        r.check()
        XCTAssertEqual(w.last.event, .away)
        w.later(600)
        r.check()
        XCTAssertEqual(w.last.hidden, 600, accuracy: 0.05)
    }

    /// if the app really is on the screen, the picture of the new minute shows it
    func testTheMinutePutsItRight() {
        let w = Watch(place), r = w.recorder!
        r.seen(dimmed: false, hidden: false)
        r.seen(dimmed: false, hidden: true)
        w.later(5)
        r.seen(dimmed: true, hidden: true)
        for _ in 0..<5 {
            w.later(60)
            r.minute(dimmed: true)
        }
        XCTAssertEqual(w.last.still, 305, accuracy: 0.05)
        XCTAssertEqual(w.last.hidden, 0)
    }

    func testFirstLineWaitsForTheLevel() {
        let w = Watch(place), r = w.recorder!
        w.reading.battery = nil
        r.seen(dimmed: false, hidden: false)
        XCTAssertEqual(w.events, [])
        w.later(5)
        w.reading.battery = 64
        r.check()
        XCTAssertEqual(w.events, ["start"])
        XCTAssertEqual(w.last.battery, 64)
        XCTAssertEqual(w.last.awake, 5, accuracy: 0.05)
    }

    func testWritesEvenWithoutALevel() {
        let w = Watch(place), r = w.recorder!
        w.reading.battery = nil
        r.seen(dimmed: false, hidden: false)
        w.later(61)
        r.minute(dimmed: false)
        XCTAssertEqual(w.events, ["start"])
        XCTAssertNil(w.last.battery)
    }

    // MARK: cost

    /// What one line costs, with everything that belongs to it except asking the watch for its values.
    func testCostOfALine() throws {
        let w = Watch(place), r = w.recorder!
        r.seen(dimmed: false, hidden: false)
        let n = 5000, began = processor()
        for i in 0..<n {
            w.later(5)
            r.seen(dimmed: i % 2 == 0, hidden: false)
        }
        XCTAssertEqual(w.file.entries().count, n + 1)      // waits for the file, but also reads it all
        let written = processor()
        _ = w.file.entries()
        let each = (written - began - (processor() - written)) / Double(n) * 1000
        print(String(format: "FLOW LOG one line %.4f ms, %d bytes", each, try Data(contentsOf: place).count / n))
        XCTAssertLessThan(each, 2)
    }

    private func processor() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
}
