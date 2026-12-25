import ImageIO
import UniformTypeIdentifiers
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

    // MARK: glass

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
                print("FLOW jump \(h):\(m) \(style.name) p98 \(p98)")
                XCTAssertLessThan(p98, 9, "\(h):\(m) \(style.name)")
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

    func testWristCalmsDown() {
        var w = FlowWrist()
        for i in 0..<60 { w.add(x: i % 2 == 0 ? 0.4 : -0.1, y: 0.2) }
        XCTAssertGreaterThan(length(w.push), 0.1)
        for _ in 0..<120 { w.add(x: 0.2, y: 0.2) }
        XCTAssertLessThan(length(w.push), 0.05)
    }

    // MARK: pictures to look at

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
                          setup: FlowGlass.Setup(rows: rows, rim: 1.5 + 0.5 * dimmed, thinner: look.thinner), dimmed: dimmed)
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
            for (h, m) in [(1, 23), (4, 56), (17, 48), (9, 30)] { try shot("digits-\(style.name)-\(h)-\(m)", h, m, look("jetblack", style)) }
            for h in [0, 1, 5, 8, 10, 11, 14, 17, 20, 21, 23] { try shot("hour-\(style.name)-\(h)", h, 0, look("hero02", style)) }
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
        var thin: Float = 0
        let glass = time(30) {
            thin += 0.01
            renderer.draw(light: light, field: field, look: l, setup: FlowGlass.Setup(thinner: thin), dimmed: 0)
        }
        let begin = Date()
        _ = FlowField(hour: 14, minute: 58, style: .two)
        let shape = Date().timeIntervalSince(begin) * 1000
        try "light \(step) ms, draw \(draw) ms, image \(copy) ms, draw with new glass \(glass) ms, shapes \(shape) ms\n".write(to: folder.appendingPathComponent("speed.txt"), atomically: true, encoding: .utf8)
    }
}
