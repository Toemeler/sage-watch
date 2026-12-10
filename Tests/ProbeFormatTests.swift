import XCTest
@testable import Sage

final class ProbeFormatTests: XCTestCase {
    func testStreamNamesHaveNoUnderscore() {
        // chunk names are "<stream>_<stamp>.csv": an underscore in a stream name would break stream(ofFile:)
        for s in ProbeFormat.all {
            XCTAssertFalse(s.contains("_"), s)
            XCTAssertEqual(RecordingFormat.stream(ofFile: "\(s)_20261128-120000.csv"), s)
        }
    }

    func testEveryStreamHasAHeaderStartingWithTime() {
        for s in ProbeFormat.all {
            XCTAssertTrue(ProbeFormat.header(of: s).hasPrefix("unix_"), s)
        }
    }

    func testNightAccelerometerMatchesTheSystemLog() {
        // the sleep analysis reads both as raw x,y,z (g); asleep the watch writes probe-accel instead of device motion
        XCTAssertEqual(ProbeFormat.header(of: ProbeFormat.accel), ProbeFormat.gapAccelHeader)
        XCTAssertTrue(ProbeFormat.all.contains(ProbeFormat.accel))
        // the snapshot pings must arrive before the watch stops sending
        XCTAssertGreaterThan(ProbeLink.liveFor, 2 * ProbeLink.livePing)
    }

    func testShortType() {
        XCTAssertEqual(ProbeFormat.shortType("HKQuantityTypeIdentifierHeartRate"), "HeartRate")
        XCTAssertEqual(ProbeFormat.shortType("HKCategoryTypeIdentifierSleepAnalysis"), "SleepAnalysis")
        XCTAssertEqual(ProbeFormat.shortType("Custom"), "Custom")
    }

    func testFieldHasNoCommas() {
        XCTAssertEqual(ProbeFormat.field("Tom's Watch, Ultra\n2"), "Tom's Watch; Ultra 2")
    }

    func testWaveRoundTrip() {
        let values: [Float] = [0.98, 1.02, 1.5, 0]
        XCTAssertEqual(ProbeLink.unpackWave(ProbeLink.packWave(values)), values)
        XCTAssertEqual(ProbeLink.unpackWave(Data()), [])
    }

    func testCoreMotionTimeFix() {
        // device motion: seconds since boot
        XCTAssertEqual(RecordingFormat.unixTime(logTimestamp: 1000, bootOffset: 1_700_000_000), 1_700_001_000)
        // the altimeter on watchOS 27: seconds since 2001
        XCTAssertEqual(RecordingFormat.unixTime(logTimestamp: 800_000_000, bootOffset: 5), 1_778_307_200)
    }

    func testStreamDataReadsChunksInOrder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("probe-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let header = ProbeFormat.pressureHeader
        try "\(header)\n10.000,101.3,0.0\n11.000,101.2,0.1\n".write(to: dir.appendingPathComponent("probe-baro_20261128-120000.csv"), atomically: true, encoding: .utf8)
        try "\(header)\n12.000,101.1,0.2\n".write(to: dir.appendingPathComponent("probe-baro_20261128-120200.csv"), atomically: true, encoding: .utf8)
        let d = ProbeStreamData.load(segment: dir, stream: ProbeFormat.pressure)
        XCTAssertEqual(d.totalLines, 3)
        XCTAssertEqual(d.times, [10, 11, 12])
        XCTAssertEqual(d.numericColumns, [1, 2])
        let s = d.series(column: 1)
        XCTAssertEqual(s.t, [10, 11, 12])
        for (got, want) in zip(s.v, [101.3, 101.2, 101.1]) { XCTAssertEqual(got, want, accuracy: 1e-4) }
        XCTAssertEqual(d.newest.count, 3)
    }

    func testHealthStreamSplitsByType() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("probe-health-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = ProbeFormat.healthHeader + "\n"
            + "20.000,25.000,HeartRate,70.0000,count/min,Watch,Watch\n"
            + "10.000,15.000,HeartRate,60.0000,count/min,Watch,Watch\n"
            + "12.000,12.000,RespiratoryRate,14.0000,count/min,Watch,Watch\n"
        try text.write(to: dir.appendingPathComponent("probe-health_20261128-120000.csv"), atomically: true, encoding: .utf8)
        let d = ProbeStreamData.load(segment: dir, stream: ProbeFormat.health)
        XCTAssertEqual(d.health["HeartRate"]?.t, [10, 20])          // sorted by time
        XCTAssertEqual(d.health["HeartRate"]?.v, [60, 70])
        XCTAssertEqual(d.health["RespiratoryRate"]?.v, [14])
        XCTAssertEqual(d.healthUnits["HeartRate"], "count/min")
    }

    func testWindowStatsAreExactAndPeaksSurviveThinning() {
        var s = TimeSeries()
        for i in 0..<100_000 {
            s.t.append(Double(i) / 100)
            s.v.append(i == 54_321 ? 50 : sin(Double(i) / 1000))
        }
        let (points, stats) = SeriesWindow.cut(s, from: 0, to: 1000, buckets: 300)
        XCTAssertEqual(stats.n, 100_000)
        XCTAssertEqual(stats.max, 50)
        XCTAssertLessThanOrEqual(points.count, 602)
        XCTAssertTrue(points.contains { $0.v == 50 }, "a one-sample spike must still be drawn")
        // a narrow window: every sample, plus one neighbour on each side for the line to reach the edge
        let (few, part) = SeriesWindow.cut(s, from: 10, to: 10.05, buckets: 300)
        XCTAssertEqual(part.n, 6)
        XCTAssertEqual(few.count, 7)                 // 6 inside + the one before (the one after is the edge sample itself)
        XCTAssertEqual(SeriesWindow.nearest(s, 10.004), 1000)
        XCTAssertEqual(SeriesWindow.padded(5, 5).contains(5), true)
    }

    func testMovingAverageAndIntervalMean() {
        var s = TimeSeries()
        for i in 0..<10 { s.t.append(Double(i)); s.v.append(Double(i)) }
        // centered, 2 s wide: t-1, t, t+1 -> the value itself inside, half windows at the edges
        let ma = SeriesWindow.movingAverage(s, width: 2, from: 0, to: 9)
        XCTAssertEqual(ma.t, s.t)
        XCTAssertEqual(ma.v[0], 0.5)
        XCTAssertEqual(ma.v[5], 5)
        XCTAssertEqual(ma.v[9], 8.5)
        // per 5 s: [0,5) -> 2 at 2.5, [5,10) -> 7 at 7.5
        let iv = SeriesWindow.intervalMean(s, width: 5, from: 0, to: 9, utcOffset: 0)
        XCTAssertEqual(iv.t, [2.5, 7.5])
        XCTAssertEqual(iv.v, [2, 7])
        XCTAssertEqual(Smoothing(code: Smoothing.moving(300).code), .moving(300))
        XCTAssertEqual(Smoothing(code: Smoothing.interval(3600).code), .interval(3600))
        XCTAssertEqual(Smoothing(code: "junk"), .off)
        XCTAssertEqual(Smoothing.interval(86_400).label, "Avg per 1 d")
    }

    func testGapsAreFoundAndBreakTheLine() {
        var s = TimeSeries()
        for i in 0..<10 { s.t.append(Double(i)); s.v.append(1) }          // 0...9 every second
        for i in 100..<110 { s.t.append(Double(i)); s.v.append(2) }       // then nothing until 100
        XCTAssertEqual(SeriesWindow.gapThreshold(s), 5)
        let gaps = SeriesWindow.gaps(s, from: 0, to: 120, threshold: 5)
        XCTAssertEqual(gaps, [9...100, 109...120])                        // the hole, and after the last sample
        let pts = s.t.indices.map { ProbePoint(id: $0, t: Date(timeIntervalSince1970: s.t[$0]), v: s.v[$0]) }
        let seg = SeriesWindow.segmented(pts, gaps: gaps)
        XCTAssertEqual(seg[9].seg, 0)
        XCTAssertEqual(seg[10].seg, 1)
        // a window before the recording: all of it is a gap
        XCTAssertEqual(SeriesWindow.gaps(s, from: -100, to: -50, threshold: 5), [-100 ... -50])
    }

    func testGridSteps() {
        XCTAssertEqual(ChartGrid.timeSteps(span: 3600).0, 900)          // 1 h: every 15 min
        XCTAssertEqual(ChartGrid.timeSteps(span: 3600).1, 300)          // minor every 5 min
        XCTAssertEqual(ChartGrid.timeSteps(span: 86_400).0, 21_600)
        XCTAssertEqual(ChartGrid.valueSteps(span: 47).0, 10)
        XCTAssertEqual(ChartGrid.valueSteps(span: 47).1, 2)
        XCTAssertEqual(ChartGrid.ticks(from: 61, to: 200, step: 60, offset: 0), [120, 180])
        XCTAssertEqual(ChartGrid.values(from: -1, to: 1).major, [-1, -0.5, 0, 0.5, 1])
    }

    func testZipExportSplitsBelowTheLimit() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("zip-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        // random hex lines: compress about 2x, so 3 files of 600 kB cannot fit one 400 kB zip
        var files: [URL] = []
        for i in 0..<3 {
            var text = "unix_time,value\n"
            for _ in 0..<12_000 { text += "\(i),\(UUID().uuidString)\(UUID().uuidString)\n" }
            let u = dir.appendingPathComponent("probe-test_\(i).csv")
            try text.write(to: u, atomically: true, encoding: .utf8)
            files.append(u)
        }
        let limit: Int64 = 400_000
        let zips = try ZipExport.make(files, name: "unit-test", maxBytes: limit)
        XCTAssertGreaterThan(zips.count, 1)
        for z in zips {
            XCTAssertLessThanOrEqual(ZipExport.size(z), limit, z.lastPathComponent)
            XCTAssertTrue(z.lastPathComponent.hasPrefix("unit-test-"))
            XCTAssertEqual(z.pathExtension, "zip")
        }
        // one big file is cut by lines
        let single = try ZipExport.make([files[0]], name: "unit-single", maxBytes: 150_000)
        XCTAssertGreaterThan(single.count, 1)
        for z in single { XCTAssertLessThanOrEqual(ZipExport.size(z), 150_000) }
        // small enough: one zip with the plain name
        let one = try ZipExport.make([files[0]], name: "unit-one")
        XCTAssertEqual(one.map(\.lastPathComponent), ["unit-one.zip"])
    }

    func testSplitByLinesKeepsTheHeader() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("split-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let u = dir.appendingPathComponent("a.csv")
        try "h1,h2\n1,a\n2,b\n3,c\n4,d\n".write(to: u, atomically: true, encoding: .utf8)
        let parts = try ZipExport.splitByLines(u, into: dir)
        XCTAssertEqual(parts.count, 2)
        let a = try String(contentsOf: parts[0], encoding: .utf8)
        let b = try String(contentsOf: parts[1], encoding: .utf8)
        XCTAssertTrue(a.hasPrefix("h1,h2\n"))
        XCTAssertTrue(b.hasPrefix("h1,h2\n"))
        let rows = (a + b).split(separator: "\n").filter { $0 != "h1,h2" }
        XCTAssertEqual(rows, ["1,a", "2,b", "3,c", "4,d"])
    }

    func testSavedHistoryReadsTheLogLine() {
        let line = #"{"gps.speed m\/s":1.5,"hk.HeartRate":72,"received":1795870117.4,"t":1795870117.2}"#
        XCTAssertEqual(ProbeStore.number(after: ["\"hk.HeartRate\":"], in: line), 72)
        XCTAssertEqual(ProbeStore.number(after: ["\"gps.speed m/s\":", "\"gps.speed m\\/s\":"], in: line), 1.5)
        XCTAssertEqual(ProbeStore.number(after: ["\"received\":"], in: line), 1795870117.4)
        XCTAssertNil(ProbeStore.number(after: ["\"hk.Missing\":"], in: line))
    }

    func testReleaseTagBuildNumber() {
        XCTAssertEqual(Updater.build(ofTag: "v0.5.0-build.150"), 150)
        XCTAssertNil(Updater.build(ofTag: "v0.5.0"))
    }

    func testValueDisplay() {
        XCTAssertEqual(ProbeValue.number(72).display, "72.00")
        XCTAssertEqual(ProbeValue.number(1013.31).display, "1013.3")
        XCTAssertEqual(ProbeValue.number(0.5).display, "0.5000")
        XCTAssertEqual(ProbeValue.text("charging").display, "charging")
    }
}
