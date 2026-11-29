import XCTest
@testable import Sage

final class GestureTests: XCTestCase {
    private let rate = 50.0

    /// `seconds` of samples from `t0`, shaped by `f`
    private func samples(_ seconds: Double, from t0: Double = 0, _ f: (Double, inout GestureSample) -> Void = { _, _ in }) -> [GestureSample] {
        (0..<Int(seconds * rate)).map { i in
            let dt = Double(i) / rate
            var s = GestureSample(t: t0 + dt)
            f(dt, &s)
            return s
        }
    }

    private func run(_ s: [GestureSample], walking: Bool = false) -> [GestureKind] {
        let d = GestureDetector()
        d.walking = walking
        return s.compactMap { d.feed($0)?.kind }
    }

    func testStillIsNothing() {
        XCTAssertEqual(run(samples(10)), [])
        XCTAssertEqual(run(samples(10) { _, s in s.gx = 1; s.gz = 0 }), [])       // arm hanging down
    }

    func testTwistShake() {
        let s = samples(1) + samples(1.2, from: 1) { dt, s in s.rx = 8 * sin(2 * .pi * 3 * dt) }
        XCTAssertEqual(run(s), [.twistShake])
    }

    func testArmUp() {
        let s = samples(1) + samples(1.5, from: 1) { _, s in s.gx = -1; s.gz = 0 }
        XCTAssertEqual(run(s), [.armUp])
    }

    func testPalmFlip() {
        let s = samples(1) + samples(2, from: 1) { dt, s in s.gz = Int(dt / 0.4) % 2 == 0 ? 1 : -1 }
        XCTAssertEqual(run(s), [.palmFlip])
    }

    func testDoubleKnock() {
        let s = samples(2) { dt, s in
            if (dt >= 1.0 && dt < 1.04) || (dt >= 1.3 && dt < 1.34) { s.az = 2 }
        }
        XCTAssertEqual(run(s), [.doubleKnock])
    }

    func testCircles() {
        let s = samples(2.5) { dt, s in
            s.ry = 3 * cos(2 * .pi * dt)
            s.rz = 3 * sin(2 * .pi * dt)
        }
        XCTAssertEqual(run(s), [.circles])
    }

    func testPointAndTwist() {
        let s = samples(1) + samples(0.4, from: 1) { dt, s in s.rx = 6 * sin(2 * .pi * 2.5 * dt) } + samples(1, from: 1.4)
        XCTAssertEqual(run(s), [.pointTwist])
    }

    func testWalkingSwingIsNothing() {
        let s = samples(20) { dt, s in
            s.ax = 1.4 * sin(2 * .pi * 1.8 * dt)
            s.ry = 2 * sin(2 * .pi * 0.9 * dt)
        }
        XCTAssertEqual(run(s, walking: true), [])
    }

    func testHitCodeRoundTrip() {
        let h = GestureHit(kind: .doubleKnock, t: 1795870117.25, score: 2.5)
        XCTAssertEqual(GestureHit(code: h.code), h)
        XCTAssertNil(GestureHit(code: "nope|1|2"))
    }

    func testTurnedSampleFlipsXAndY() {
        let s = GestureSample(t: 0, ax: 1, ay: 2, az: 3, gx: -1, gy: 0, gz: 0, rx: 4, ry: 5, rz: 6).turned()
        XCTAssertEqual([s.ax, s.ay, s.az, s.gx, s.rx, s.ry, s.rz], [-1, -2, 3, 1, -4, -5, 6])
    }
}
