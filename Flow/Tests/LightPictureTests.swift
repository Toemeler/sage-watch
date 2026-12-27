import UIKit
import XCTest
@testable import SageFlow

/// The light mode as a picture. The numbers and pictures it writes are compared with the original on Windows.
final class LightPictureTests: XCTestCase {
    /// answers at once
    @MainActor
    private final class Quick: LampWay {
        var state: LampState
        init(_ state: LampState) { self.state = state }
        func read(until: Date) async throws -> LampReport { LampReport(state: state) }
        func send(_ c: LampCommand, until: Date) async throws -> LampReport {
            state = c.applied(to: state)
            return LampReport(state: state)
        }
    }

    @MainActor
    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    /// The lamp is known already, the light mode is closed.
    @MainActor
    private func ready(on: Bool, level: Int, tint: LampTint, known: Bool = true) async throws -> LightMode {
        let name = "light-picture-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        let memory = LampMemory(store: UserDefaults(suiteName: name)!)
        memory.last = LampState(on: on, level: level, tint: tint)
        let m = LightMode(control: LampControl(way: Quick(LampState(on: on, level: level, tint: tint)), memory: memory))
        guard known else { return m }
        m.open()
        try await wait("known") { m.known && m.motion.shine.at(LightMode.now) == m.motion.shine.to }
        m.close()
        try await wait("gone") { !m.motion.visible(at: LightMode.now) }
        return m
    }

    /// From open to closed again: nothing of the light mode is left in the picture.
    func testLeavesNothingBehind() {
        let light = FlowLight(), field = FlowField(hour: 10, minute: 57, style: .one), renderer = FlowRenderer(), look = FlowLook()
        for _ in 0..<60 { light.step() }
        func picture(_ lamp: LightPicture?) -> Data {
            renderer.draw(light: light, field: field, look: look, setup: FlowGlass.Setup(), dimmed: 0, lamp: lamp)
            return renderer.bytes
        }
        let plain = picture(nil)
        var m = LightMotion(colour: [1, 0.8, 0.5], dots: [[1, 0, 0], [0, 1, 0], [0, 0, 1]])
        XCTAssertEqual(picture(m.picture(at: 5, shown: 1)), plain, "closed it changes nothing")
        m.open.set(1)
        m.seen.set(1)
        for i in 0..<3 { m.dots[i].seen.set(1) }
        let open = picture(m.picture(at: 5, shown: 1))
        XCTAssertNotEqual(open, plain)
        XCTAssertEqual(picture(m.picture(at: 6, shown: 1)), open, "nothing moves by itself")
        XCTAssertEqual(picture(nil), plain)
    }

    /// the point of the digits that decides where they go
    func testCorner() {
        let f = FlowField(hour: 11, minute: 11, style: .one)
        var right = 0, top = FlowField.height
        for y in 0..<FlowField.height {
            for x in 0..<FlowField.width where f.d[y * FlowField.width + x] < 0 {
                right = max(right, x + 1)
                top = min(top, y)
            }
        }
        XCTAssertEqual(f.corner, V2(Float(right), Float(top)))
    }

    /// one more picture of the light mode costs so much more than the plain face
    func testSpeed() {
        let light = FlowLight(), field = FlowField(hour: 10, minute: 57, style: .one), renderer = FlowRenderer()
        for _ in 0..<60 { light.step() }
        var m = LightMotion(colour: [1, 0.8, 0.5], dots: Array(repeating: [1, 0, 0], count: 5))
        m.open.set(1)
        m.seen.set(1)
        m.known.set(1)
        for i in 0..<5 { m.dots[i].seen.set(1) }
        func time(_ lamp: LightPicture?) -> Double {
            let start = Date()
            for _ in 0..<90 { renderer.draw(light: light, field: field, look: FlowLook(), setup: FlowGlass.Setup(), dimmed: 0, lamp: lamp) }
            return Date().timeIntervalSince(start) / 90 * 1000
        }
        _ = time(nil)
        let plain = time(nil), open = time(m.picture(at: 5, shown: 1))
        print("FLOW light mode: a picture takes \(open) ms, the plain face \(plain) ms")
        XCTAssertLessThan(open, 16, "fast enough for 30 pictures a second, also on a busy test machine")
        guard let path = ProcessInfo.processInfo.environment["FACE_OUT"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "light mode \(open) ms, plain face \(plain) ms\n".write(to: folder.appendingPathComponent("light-speed.txt"), atomically: true, encoding: .utf8)
    }

    /// the same moments as `tools/lightmode.js` asks from the original
    @MainActor
    func testPictures() async throws {
        guard let path = ProcessInfo.processInfo.environment["FACE_OUT"] else { throw XCTSkip("no FACE_OUT") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let light = FlowLight(), renderer = FlowRenderer(), field = FlowField(hour: 10, minute: 57, style: .one)
        for _ in 0..<240 { light.step() }
        func save(_ q: UnsafePointer<Float>, _ n: Int, _ name: String) throws {
            try Data(bytes: q, count: n * 4).write(to: folder.appendingPathComponent("light-\(name).f32"))
        }
        try save(light.red, FlowLight.dw * FlowLight.dh, "red")
        try save(light.blue, FlowLight.dw * FlowLight.dh, "blue")
        try save(field.d, FlowField.width * FlowField.height, "shape")
        var look = FlowLook()
        look.color = FlowColor.index(of: "hero02")
        look.nextColor = look.color

        var numbers: [String: [Float]] = [:]
        func shot(_ name: String, _ m: LightMode, at t: Double) throws {
            let p = m.motion.picture(at: t, shown: 1), s = p.look
            renderer.draw(light: light, field: field, look: look, setup: FlowGlass.Setup(), dimmed: 0, lamp: p)
            try renderer.bytes.write(to: folder.appendingPathComponent("light-\(name).rgba"))
            let image = try XCTUnwrap(renderer.image())
            try XCTUnwrap(UIImage(cgImage: image).pngData()).write(to: folder.appendingPathComponent("light-\(name).png"))
            var n: [Float] = [p.open, s.seen, s.lit, s.milky, s.body.x, s.body.y, s.body.w, s.body.h, s.knob.x, s.knob.y, s.knob.w, s.knob.h]
            n += [s.fill.red, s.fill.green, s.fill.blue, s.halo.red, s.halo.green, s.halo.blue, s.bar, s.level]
            for d in p.dots { n += [d.x, d.y, d.radius, d.seen, d.ring, d.tint.red, d.tint.green, d.tint.blue] }
            numbers[name] = n
        }

        let on = try await ready(on: true, level: 70, tint: LampPreset.start[0].tint)
        // the original moves in steps of 1/240 s, and it begins exactly when it is touched
        func steps(_ n: Int) -> Double { Double(n) / 240 }
        on.open()
        var t = on.motion.open.from
        for (name, later) in [("open04", 10), ("open10", 24), ("open24", 58), ("open32", 77), ("settled", 720)] { try shot(name, on, at: t + steps(later)) }
        try await wait("there") { on.motion.seen.at(LightMode.now) == 1 && on.motion.level.at(LightMode.now) == 0.7 }
        on.toggle()
        t = on.motion.lit.from
        try shot("toggle", on, at: t + steps(29))
        try await wait("still") { on.motion.lit.at(LightMode.now) == 0 && on.motion.knob.at(LightMode.now) == 0 && on.motion.shine.at(LightMode.now) == 0 }
        try shot("off", on, at: LightMode.now)
        on.close()

        let blue = try await ready(on: true, level: 60, tint: LampPreset.start[4].tint)
        blue.open()
        try await wait("there") { blue.motion.seen.at(LightMode.now) == 1 && blue.motion.dots[4].seen.at(LightMode.now) == 1 }
        try shot("blue", blue, at: LightMode.now)
        blue.close()
        t = blue.motion.seen.from
        try shot("close", blue, at: t + steps(22))
        try shot("close2", blue, at: t + steps(72))

        let new = try await ready(on: false, level: 70, tint: LampPreset.start[0].tint, known: false)
        new.open()
        t = new.motion.open.from
        // before the lamp has answered; three seconds later the knob would breathe
        try shot("unknown", new, at: t + steps(94))

        try JSONEncoder().encode(numbers).write(to: folder.appendingPathComponent("light-numbers.json"))
    }
}
