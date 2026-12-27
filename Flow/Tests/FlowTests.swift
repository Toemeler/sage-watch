import ImageIO
import SwiftUI
import WatchConnectivity
import UniformTypeIdentifiers
import UIKit
import XCTest
@testable import SageFlow

final class FlowTests: XCTestCase {
    // MARK: light

    func testLightStaysCalmAndForms() {
        let light = FlowLight()
        for _ in 0..<240 { light.step() }
        var top: Float = 0, lit = 0
        for i in 0..<(FlowLight.dw * FlowLight.dh) {
            XCTAssertTrue(light.red[i].isFinite)
            top = max(top, light.red[i])
            if light.red[i] > 0.2 { lit += 1 }
        }
        XCTAssertGreaterThan(top, 0.8)
        XCTAssertLessThan(top, 20)
        let share = Double(lit) / Double(FlowLight.dw * FlowLight.dh)
        XCTAssertGreaterThan(share, 0.1)
        XCTAssertLessThan(share, 0.95)
    }

    func testLightSurvivesHardShaking() {
        let light = FlowLight()
        for i in 0..<300 { light.step(wrist: i % 2 == 0 ? V2(0.999, -0.999) : V2(-0.999, 0.999)) }
        for i in 0..<(FlowLight.dw * FlowLight.dh) { XCTAssertTrue(light.red[i].isFinite) }
    }

    /// while the look is changed nothing moves, only the colour gathers
    func testLightStandsStill() {
        let light = FlowLight()
        for _ in 0..<120 { light.step() }
        let before = Array(UnsafeBufferPointer(start: light.red, count: FlowLight.dw * FlowLight.dh))
        for _ in 0..<60 { light.step(speed: 0) }
        for i in before.indices { XCTAssertGreaterThan(light.red[i], before[i] - 0.05) }
    }

    func testGoesToAlwaysOnAndBack() {
        let engine = FlowEngine()
        var count = 0, last: CGImage?
        engine.show = { image in
            count += 1
            last = image
        }
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func brightness() -> Double {
            guard let data = last?.dataProvider?.data as Data? else { return -1 }
            return Double(data.reduce(0) { $0 + Int($1) }) / Double(data.count)
        }
        engine.run()
        wait(3)
        XCTAssertGreaterThan(count, 20)
        let awake = brightness()
        engine.still(at: Date())
        wait(3)
        let resting = count
        XCTAssertLessThan(brightness(), awake)
        wait(1)
        XCTAssertEqual(count, resting, "always-on is one still picture")
        engine.still(at: Date())
        wait(1)
        XCTAssertEqual(count, resting + 1, "one new picture per minute")
        engine.run()
        wait(2)
        XCTAssertGreaterThan(count, resting + 10)
        engine.pause()
    }

    /// No picture waits for the digits of a new minute, only the very first one: not when the hour changes a moment after the
    /// start, not in always-on, not when the wrist goes up.
    func testNewMinuteHoldsNothingUp() {
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let hour = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: Date())!
        let ahead = hour.addingTimeInterval(-0.4).timeIntervalSince(Date())
        let engine = FlowEngine()
        engine.date = { Date().addingTimeInterval(ahead) }
        engine.run()
        wait(2.5)
        XCTAssertEqual(engine.digits.time, FlowTime(hour))
        XCTAssertEqual(engine.digits.waited, 1, "right after the start")
        engine.still(at: engine.date())
        wait(2)
        engine.run()
        wait(1)
        XCTAssertEqual(engine.digits.waited, 1, "wrist up")
        engine.pause()
        for minute in 1...3 {
            let date = hour.addingTimeInterval(Double(minute) * 60)
            engine.still(at: date)
            wait(1)
            XCTAssertEqual(engine.digits.time, FlowTime(date))
        }
        XCTAssertEqual(engine.digits.waited, 1, "always-on")
        engine.pause()
    }

    /// the green tag and the colour column stand where they were measured
    func testEditorPlaces() {
        XCTAssertEqual(EditSizes.tag("").height, 14.5)
        XCTAssertEqual(EditSizes.tagTop("I"), 182)
        XCTAssertEqual(EditSizes.tag("DIAMANTSCHWARZ").height, 26.5, "too long for one line")
        XCTAssertLessThanOrEqual(EditSizes.tag("DIAMANTSCHWARZ").width, EditSizes.nameWidth + 6)
        XCTAssertEqual(EditSizes.column.top, 15.5)
        XCTAssertEqual(EditSizes.column.bottom, 192)
        let empty = NSAttributedString(string: "", attributes: [.font: UIFont.systemFont(ofSize: 10, weight: .heavy)])
            .boundingRect(with: CGSize(width: 71, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        print("FLOW empty name \(empty.height), ten point line \(UIFont.systemFont(ofSize: 10, weight: .heavy).lineHeight)")
        for c in FlowColor.all { print("FLOW tag \(c.name.uppercased()) \(EditSizes.tag(c.name.uppercased()))") }
        XCTAssertEqual(EditSizes.dot(0), 1)
        XCTAssertEqual(EditSizes.dot(95), 0, accuracy: 0.001)
    }

    // MARK: glass

    private static func name(_ style: FlowStyle) -> String { style == .one ? "I" : "II" }

    /// memory of pictures that nobody shows any more is given back
    func testPicturesGiveMemoryBack() throws {
        let light = FlowLight(), renderer = FlowRenderer(), field = FlowField(hour: 10, minute: 9, style: .one)
        let setup = FlowGlass.Setup(rows: V2(1, 1), rim: 1.5)
        func picture() throws -> CGImage {
            renderer.draw(light: light, field: field, look: FlowLook(), setup: setup, dimmed: 0)
            return try XCTUnwrap(renderer.image())
        }
        // somebody holds on to 30 pictures: each one needs its own memory
        var held = try (0..<30).map { _ in try picture() }
        XCTAssertGreaterThanOrEqual(renderer.pageCount, 30)
        held = []
        for _ in 0..<5 { _ = try picture() }
        XCTAssertLessThanOrEqual(renderer.pageCount, 4)
    }

    /// FlowCore.c draws the glass, FlowGlass.swift describes it: after a change in one of them the other has to follow
    func testQuickPicture() {
        let light = FlowLight()
        for _ in 0..<200 { light.step() }
        let quick = FlowRenderer(), model = FlowRenderer()
        defer { FlowRenderer.quick = true }
        var look = FlowLook()
        look.color = FlowColor.index(of: "jetblack")
        look.nextColor = look.color
        for (h, m, style, dimmed, cover, blend) in [(22, 36, FlowStyle.one, Float(0), Float(0), Float(0)), (14, 58, .two, 0, 0, 0), (10, 0, .two, 0.3, 0, 0),
                                                    (9, 47, .one, 1, 0, 0), (22, 36, .two, 0, 1, 0), (22, 36, .one, 0, 0.4, 0.3)] {
            look.style = style
            look.nextStyle = blend > 0 ? (style == .one ? .two : .one) : style
            look.styleBlend = blend
            look.cover = cover
            let field = FlowField(hour: h, minute: m, style: look.shownStyle)
            let setup = FlowGlass.Setup(rows: V2(1 - 0.05 * dimmed, 1 - 0.04 * dimmed), rim: 1.5 + 0.5 * dimmed)
            FlowRenderer.quick = true
            quick.draw(light: light, field: field, look: look, setup: setup, dimmed: dimmed)
            FlowRenderer.quick = false
            model.draw(light: light, field: field, look: look, setup: setup, dimmed: dimmed)
            var biggest = 0, off = 0
            for (a, b) in zip(quick.bytes, model.bytes) where a != b {
                biggest = max(biggest, abs(Int(a) - Int(b)))
                off += 1
            }
            XCTAssertLessThanOrEqual(biggest, 2, "\(h):\(m), style \(style), always-on \(dimmed), background off \(cover)")
            XCTAssertLessThan(off, quick.bytes.count / 20)
        }
    }

    /// a made-up digit file: a square of 80 pt with a round hole
    static func sampleFile() throws -> Data {
        let k = 0.25 * 0.5522847
        let hole: [[[Double]]] = [
            [[0.75, -0.5], [0.75, -0.5 + k], [0.5 + k, -0.25], [0.5, -0.25]], [[0.5, -0.25], [0.5 - k, -0.25], [0.25, -0.5 + k], [0.25, -0.5]],
            [[0.25, -0.5], [0.25, -0.5 - k], [0.5 - k, -0.75], [0.5, -0.75]], [[0.5, -0.75], [0.5 + k, -0.75], [0.75, -0.5 - k], [0.75, -0.5]],
        ]
        let square: [[[Double]]] = [[[0, 0], [1, 0]], [[1, 0], [1, -1]], [[1, -1], [0, -1]], [[0, -1], [0, 0]]]
        let row = [[["g": "a", "x": 30.0] as [String: Any]]]
        let rows = Array(repeating: row[0], count: 60)
        let hours = Array(repeating: ["g": "a", "s": 120.0, "x": 21.0, "y": 158.5] as [String: Any], count: 24)
        return try JSONSerialization.data(withJSONObject: ["size": 80, "base": [93, 179], "glyphs": ["a": [square, hole]],
                                                           "rows": ["1": rows, "2": rows], "hours": ["1": hours, "2": hours]])
    }

    func testExactOutlines() throws {
        let file = try XCTUnwrap(FlowOutlines(Self.sampleFile()))
        XCTAssertNil(FlowOutlines(Data("{}".utf8)))
        let f = FlowField(hour: 10, minute: 9, style: .one, outlines: file)
        func at(_ x: Int, _ y: Int) -> Int { y * 2 * FlowField.width + x * 2 }
        // pixel centres are a quarter point further
        XCTAssertEqual(f.d[at(35, 53)], -5.25, accuracy: 0.01)
        XCTAssertEqual(f.nx[at(35, 53)], -1, accuracy: 0.001)
        XCTAssertEqual(f.ny[at(35, 53)], 0, accuracy: 0.001)
        XCTAssertEqual(f.d[at(70, 53)], 20 - 0.354, accuracy: 0.05)
        XCTAssertEqual(f.d[at(20, 53)], 9.75, accuracy: 0.01)
        XCTAssertEqual(f.d[at(35, 141)], -5.25, accuracy: 0.01)
        let large = FlowField(hour: 10, minute: 0, style: .two, outlines: file)
        XCTAssertEqual(large.d[at(26, 98)], -5.25, accuracy: 0.01)
    }

    func testStyleFades() {
        var l = FlowLook()
        XCTAssertEqual(l.ink, 1)
        l.nextStyle = .two
        XCTAssertEqual(l.ink, 1, accuracy: 0.001)
        l.styleBlend = 0.5
        XCTAssertEqual(l.ink, 0, accuracy: 0.001)
        XCTAssertEqual(l.shownStyle, .two)
        l.styleBlend = 0.9
        XCTAssertGreaterThan(l.ink, 0.8)
    }

    /// the lens magnifies jumps of the edge direction into cracks, so there must be none
    func testNoCracks() {
        for (h, m) in [(22, 36), (14, 58), (9, 47), (10, 0), (3, 0), (23, 0)] {
            for style in FlowStyle.allCases {
                let f = FlowField(hour: h, minute: m, style: style)
                var jumps: [Float] = []
                for y in 0..<FlowField.height {
                    for x in 1..<FlowField.width {
                        let i = y * FlowField.width + x
                        // only where the lens is strong; the middle of a thin stroke has a real seam
                        let reach: Float = style == .one ? -6 : -4
                        guard f.d[i] < 0, f.d[i] > reach, f.d[i - 1] < 0, f.d[i - 1] > reach else { continue }
                        let size = length(V2(f.nx[i], f.ny[i])) * length(V2(f.nx[i - 1], f.ny[i - 1]))
                        let dot = (f.nx[i] * f.nx[i - 1] + f.ny[i] * f.ny[i - 1]) / max(size, 1e-6)
                        jumps.append(acos(min(1, max(-1, dot))) * 180 / .pi)
                    }
                }
                jumps.sort()
                XCTAssertGreaterThan(jumps.count, 5000)
                let p98 = jumps[jumps.count * 98 / 100]
                print("FLOW jump \(h):\(m) \(Self.name(style)) p98 \(p98)")
                XCTAssertLessThan(p98, 9, "\(h):\(m) \(Self.name(style))")
            }
        }
    }

    /// a digit made of several strokes is one piece of glass: its depth is the way to the common outline
    func testNoSeamsInsideDigits() {
        let w = FlowField.width, h = FlowField.height
        for (hour, minute) in [(14, 47), (23, 56), (18, 9)] {
            let f = FlowField(hour: hour, minute: minute, style: .two)
            var worst: Float = 0
            for y in stride(from: 20, to: h - 20, by: 3) {
                for x in stride(from: 1, to: w - 1, by: 3) where f.d[y * w + x] < -1 {
                    var near: Float = 99
                    for v in max(0, y - 24)...min(h - 1, y + 24) {
                        for u in max(0, x - 24)...min(w - 1, x + 24) where f.d[v * w + u] >= 0 {
                            near = min(near, length(V2(Float(u - x), Float(v - y))) / 2)
                        }
                    }
                    worst = max(worst, abs(near + f.d[y * w + x]))
                }
            }
            print("FLOW depth \(hour):\(minute) worst \(worst)")
            XCTAssertLessThan(worst, 0.8, "\(hour):\(minute)")
        }
    }

    /// the shadow of the small time reaches 14 points far: until there the distance has no jump, or there would be dark boxes
    func testDistanceReachesFar() {
        let w = FlowField.width, h = FlowField.height
        for (hour, minute, style) in [(10, 57, FlowStyle.one), (23, 46, .two), (10, 0, .one)] {
            let f = FlowField(hour: hour, minute: minute, style: style)
            var worst: Float = 0
            for y in 0..<(h - 1) {
                for x in 0..<(w - 1) {
                    let i = y * w + x, here = f.d[i], right = f.d[i + 1], down = f.d[i + w]
                    if min(here, right) < 14 { worst = max(worst, abs(here - right)) }
                    if min(here, down) < 14 { worst = max(worst, abs(here - down)) }
                }
            }
            XCTAssertLessThan(worst, 1.5, "\(hour):\(minute)")
        }
    }

    func testDigitsStayOnScreenAndApart() {
        for style in FlowStyle.allCases {
            for minute in 0..<60 {
                let f = FlowField(hour: minute % 24, minute: minute, style: style)
                var inside = 0
                for y in 0..<FlowField.height {
                    for x in 0..<FlowField.width where f.d[y * FlowField.width + x] < 0 {
                        inside += 1
                        XCTAssertTrue(x > 2 && x < FlowField.width - 3 && y > 8 && y < FlowField.height - 9)
                    }
                }
                XCTAssertGreaterThan(inside, 9000)
            }
        }
    }

    // MARK: time, options, motion

    func testTime() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let date = c.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 22, minute: 36))!
        XCTAssertEqual(FlowTime(date, calendar: c, uses24Hours: true), FlowTime(hour: 22, minute: 36))
        XCTAssertEqual(FlowTime(date, calendar: c, uses24Hours: false), FlowTime(hour: 10, minute: 36))
        let midnight = c.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 0, minute: 5))!
        XCTAssertEqual(FlowTime(midnight, calendar: c, uses24Hours: true), FlowTime(hour: 0, minute: 5))
        XCTAssertEqual(FlowTime(midnight, calendar: c, uses24Hours: false), FlowTime(hour: 12, minute: 5))
    }

    func testColours() {
        XCTAssertEqual(FlowColor.all.count, 22)
        XCTAssertEqual(Set(FlowColor.all.map(\.id)).count, 22)
        XCTAssertEqual(FlowColor.all[FlowColor.index(of: "gone")].id, "jetblack")
        for c in FlowColor.all {
            for stops in [c.active, c.dimmed, c.swatch] {
                XCTAssertEqual(stops.first!.0, 0)
                XCTAssertEqual(stops.last!.0, 1)
                XCTAssertEqual(stops.map { $0.0 }, stops.map { $0.0 }.sorted())
                XCTAssertEqual(FlowRamp(stops).values.count, 512)
            }
        }
    }

    func testCurves() {
        XCTAssertEqual(FlowCurve.waking(0), 1, accuracy: 0.001)
        XCTAssertEqual(FlowCurve.waking(1), 0, accuracy: 0.001)
        XCTAssertEqual(FlowCurve.rows(0).x, 0.95, accuracy: 0.001)
        XCTAssertEqual(FlowCurve.rows(3).x, 1, accuracy: 0.003)
        XCTAssertEqual(FlowCurve.rows(3).y, 1, accuracy: 0.003)
    }

    /// the crown's own movement is shown as it is, its last bit to a colour as a short glide
    func testColourGlidesToRest() {
        var g = FlowGlide(4)
        for i in 1...20 {
            g.move(to: 4 + 0.043 * Double(i))
            XCTAssertFalse(g.moving, "no delay while the crown turns")
        }
        var places = [g.place]
        g.move(to: 5)
        while g.moving {
            places.append(g.place)
            g.tick()
        }
        places.append(g.place)
        XCTAssertEqual(g.place, 5)
        XCTAssertGreaterThan(places.count, 5)
        XCTAssertLessThan(places.count, 14, "half a second at the most")
        for (a, b) in zip(places, places.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b, a, "never back")
            XCTAssertLessThan(b - a, 0.06, "never a jump")
        }

        // spun fast: it starts softly and then follows without delay
        var fast = FlowGlide(0), last = 0.0
        for i in 1...40 {
            fast.move(to: 0.3 * Double(i))
            XCTAssertGreaterThanOrEqual(fast.place, last)
            last = fast.place
            fast.tick()
        }
        XCTAssertEqual(fast.place, 12, accuracy: 0.001)
    }

    func testWristCalmsDown() {
        var w = FlowWrist()
        for i in 0..<60 { w.add(x: i % 2 == 0 ? 0.4 : -0.1, y: 0.2) }
        XCTAssertGreaterThan(length(w.push), 0.1)
        for _ in 0..<120 { w.add(x: 0.2, y: 0.2) }
        XCTAssertLessThan(length(w.push), 0.05)
    }

    /// An app can have only one connection to the watch. The lamp and the battery log share it.
    func testOneConnectionForLampAndLog() throws {
        guard WCSession.isSupported() else { throw XCTSkip("no WatchConnectivity") }
        XCTAssertTrue(WCSession.default.delegate === FlowPhoneLink.shared)
        for s in ["session:didReceiveMessage:replyHandler:", "session:didReceiveFile:", "session:activationDidCompleteWithState:error:"] {
            XCTAssertTrue(FlowPhoneLink.shared.responds(to: NSSelectorFromString(s)), s)
        }
    }

    /// a file from the watch, as it arrives on the iPhone
    func testLogArrives() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var a = FlowEntry(), b = FlowEntry()
        (a.number, a.time, a.event, a.battery) = (1, 1_767_000_000, .start, 80)
        (b.number, b.time, b.event, b.battery, b.awake) = (2, 1_767_007_200, .tick, 70, 7200)
        let sent = folder.appendingPathComponent("sent.csv")
        try FlowLogFile.text([a, b]).write(to: sent)
        let inbox = FlowInbox(file: FlowLogFile(url: folder.appendingPathComponent("here.csv"), limit: 100_000))
        for _ in 1...2 { inbox.take(sent) }     // twice does no harm
        try FileManager.default.removeItem(at: sent)
        for _ in 0..<50 where inbox.summary == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        XCTAssertEqual(try XCTUnwrap(inbox.summary?.front.perHour), 5, accuracy: 0.001)
        XCTAssertEqual(inbox.file.entries().count, 2)
    }

    func testLogStaysOutOfBackups() throws {
        let folder = FlowLogFile.place("test.csv").deletingLastPathComponent()
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertGreaterThan(FlowMeter.processor, 0)
        XCTAssertGreaterThan(FlowMeter.memory, 1)
        XCTAssertGreaterThan(FlowMeter.clock, 0)
    }

    // MARK: pictures to look at

    /// the battery part of the iPhone app, with made-up numbers
    @MainActor
    func testBatteryPicture() throws {
        XCTAssertEqual(FlowBattery.percent(6.25), "6,2 % pro Std.")
        XCTAssertEqual(FlowBattery.time(0.5), "30 Min.")
        XCTAssertEqual(FlowBattery.time(14.17), "14 Std. 10 Min.")
        guard let path = ProcessInfo.processInfo.environment["FACE_OUT"] else { throw XCTSkip("no FACE_OUT") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var s = FlowSummary([])
        s.last = Date(timeIntervalSince1970: 1_767_000_000)
        s.awake = .init(hours: 0.9, percent: 11, steps: 11)
        s.still = .init(hours: 13.3, percent: 77, steps: 77)
        s.background = .init(hours: 2.1, percent: 12, steps: 12)
        s.without = .init(hours: 7.5, percent: 21, steps: 1)
        for (name, value) in [("phone-battery", s), ("phone-battery-little", FlowSummary([])), ("phone-battery-none", nil)] as [(String, FlowSummary?)] {
            let card = FlowBattery(summary: value, file: folder).frame(width: 343).padding(16).background(Color.black).environment(\.colorScheme, .dark)
            let picture = ImageRenderer(content: card)
            picture.scale = 2
            try XCTUnwrap(picture.uiImage?.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
        }
    }

    func testPictures() throws {
        guard let path = ProcessInfo.processInfo.environment["FACE_OUT"] else { throw XCTSkip("no FACE_OUT") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let renderer = FlowRenderer(), light = FlowLight()
        func look(_ color: String, _ style: FlowStyle = .one, cover: Float = 0) -> FlowLook {
            let c = FlowColor.index(of: color)
            return FlowLook(style: style, nextStyle: style, styleBlend: 0, cover: cover, color: c, nextColor: c, colorBlend: 0)
        }
        func shot(_ name: String, _ h: Int, _ m: Int, _ look: FlowLook, dimmed: Float = 0) throws {
            let rows: V2 = dimmed > 0 ? V2(0.95, 0.95) : V2(1, 1)
            renderer.draw(light: light, field: FlowField(hour: h, minute: m, style: look.shownStyle), look: look,
                          setup: FlowGlass.Setup(rows: rows, rim: 1.5 + 0.5 * dimmed), dimmed: dimmed)
            let image = try XCTUnwrap(renderer.image())
            XCTAssertEqual(image.width, 324)
            XCTAssertEqual(image.height, 394)
            let url = folder.appendingPathComponent(name + ".png")
            let target = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(target, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(target))
        }
        for step in 1...420 {
            light.step()
            if [105, 195, 210].contains(step) { try shot("line\(step)", 12, 49, look("jetblack")) }
            if [60, 150, 240, 420].contains(step) {
                try shot("step\(step)", 22, 36, look("jetblack"))
                try Data(bytes: light.red, count: FlowLight.dw * FlowLight.dh * 4).write(to: folder.appendingPathComponent("red\(step).f32"))
            }
        }
        for c in FlowColor.all { try shot("color-" + c.id, 10, 9, look(c.id)) }
        for style in FlowStyle.allCases {
            for (h, m) in [(1, 23), (4, 56), (17, 48), (9, 30)] { try shot("digits-\(Self.name(style))-\(h)-\(m)", h, m, look("jetblack", style)) }
            for h in [0, 1, 5, 8, 10, 11, 14, 17, 20, 21, 23] { try shot("hour-\(Self.name(style))-\(h)", h, 0, look("hero02", style)) }
        }
        try shot("background-off", 22, 36, look("jetblack", cover: 1))
        try shot("always-on", 22, 36, look("jetblack"), dimmed: 1)
        try shot("always-on-hero", 22, 36, look("hero01"), dimmed: 1)
        for t in [0.25, 0.49, 0.51, 0.75] {
            var l = look("jetblack")
            l.nextStyle = .two
            l.styleBlend = Float(t)
            try shot("change-\(Int(t * 100))", 22, 36, l)
        }

        // everything needed to calculate one picture a second time elsewhere and compare
        func save(_ q: UnsafePointer<Float>, _ n: Int, _ name: String) throws {
            try Data(bytes: q, count: n * 4).write(to: folder.appendingPathComponent(name))
        }
        let whole = FlowField.width * FlowField.height
        try save(light.red, FlowLight.dw * FlowLight.dh, "check-red.f32")
        try save(light.blue, FlowLight.dw * FlowLight.dh, "check-blue.f32")
        for (name, style, color, dimmed) in [("one", FlowStyle.one, "hero01", Float(0)), ("two", .two, "jetblack", 0), ("dim", .two, "hero02", 1)] {
            let shape = FlowField(hour: 22, minute: 36, style: style)
            try save(shape.d, whole, "check-\(name).f32")
            renderer.draw(light: light, field: shape, look: look(color, style),
                          setup: FlowGlass.Setup(rows: dimmed > 0 ? V2(0.95, 0.95) : V2(1, 1), rim: 1.5 + 0.5 * dimmed), dimmed: dimmed)
            try renderer.bytes.write(to: folder.appendingPathComponent("check-\(name).rgba"))
        }
        let sample = try Self.sampleFile()
        try sample.write(to: folder.appendingPathComponent("check-outline.json"))
        let exact = FlowField(hour: 22, minute: 36, style: .two, outlines: FlowOutlines(sample))
        try save(exact.d, whole, "check-outline.f32")

        // how long one picture takes on this machine
        let field = FlowField(hour: 22, minute: 36, style: .one), l = look("jetblack")
        func time(_ rounds: Int, _ work: () -> Void) -> Double {
            let start = Date()
            for _ in 0..<rounds { work() }
            return Date().timeIntervalSince(start) / Double(rounds) * 1000
        }
        let step = time(90) { light.step() }
        let draw = time(90) { renderer.draw(light: light, field: field, look: l, setup: FlowGlass.Setup(), dimmed: 0) }
        let copy = time(90) { _ = renderer.image() }
        var rim: Float = 1.5
        let glass = time(30) {
            rim += 0.01
            renderer.draw(light: light, field: field, look: l, setup: FlowGlass.Setup(rim: rim), dimmed: 0)
        }
        let begin = Date()
        _ = FlowField(hour: 14, minute: 58, style: .two)
        let shape = Date().timeIntervalSince(begin) * 1000
        let again = Date()
        _ = FlowField(hour: 14, minute: 58, style: .two, outlines: FlowOutlines(sample))
        let outline = Date().timeIntervalSince(again) * 1000
        try "light \(step) ms, draw \(draw) ms, image \(copy) ms, draw with new glass \(glass) ms, shapes \(shape) ms, exact outlines \(outline) ms\n".write(to: folder.appendingPathComponent("speed.txt"), atomically: true, encoding: .utf8)
    }
}
