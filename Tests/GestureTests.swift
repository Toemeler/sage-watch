import XCTest
@testable import Sage

final class GestureTests: XCTestCase {
    private let rate = 100.0

    /// `seconds` of samples from `t0`, shaped by `f`
    private func samples(_ seconds: Double, from t0: Double = 0, _ f: (Double, inout GestureSample) -> Void = { _, _ in }) -> [GestureSample] {
        (0..<Int((seconds * rate).rounded())).map { i in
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

    /// one-sample jolts of `size` g at these sample numbers, arm still
    private func jolts(_ at: [Int], size: Double, seconds: Double = 3) -> [GestureSample] {
        samples(seconds) { dt, s in
            if at.contains(Int((dt * 100).rounded())) { s.az = size }
        }
    }

    func testStillIsNothing() {
        XCTAssertEqual(run(samples(10)), [])
        XCTAssertEqual(run(samples(10) { _, s in s.gx = 1; s.gz = 0 }), [])       // arm hanging down
    }

    func testPinches() {
        XCTAssertEqual(run(jolts([100, 125], size: 0.12)), [.pinch2])
        XCTAssertEqual(run(jolts([100, 125, 150], size: 0.12)), [.pinch3])
        XCTAssertEqual(run(jolts([100, 125], size: 0.6)), [.pinch2])                  // a firm pinch is still a pinch
        XCTAssertEqual(run(jolts([100, 125], size: 1.0)), [.watchTap2])
        XCTAssertEqual(run(jolts([100], size: 0.6)), [.snap])
        XCTAssertEqual(run(jolts([100], size: 0.12)), [])                         // one soft jolt: nothing
        XCTAssertEqual(run(jolts([100, 180], size: 0.12)), [])                    // too far apart
    }

    /// the arm turning for 0.2 s before each of two big jolts along this axis
    private func swungJolts(axis: Int, size: Double = 2.0) -> [GestureSample] {
        samples(3) { dt, s in
            let n = Int((dt * 100).rounded())
            if (80..<99).contains(n) || (120..<139).contains(n) { s.rx = 1.5 }
            if n == 100 || n == 140 {
                switch axis { case 0: s.ax = size; case 1: s.ay = size; default: s.az = size }
            }
        }
    }

    func testClapAndKnock() {
        XCTAssertEqual(run(swungJolts(axis: 2)), [.clap2])
        XCTAssertEqual(run(swungJolts(axis: 0)), [.knock2])
        XCTAssertEqual(run(swungJolts(axis: 2), walking: true), [])
        XCTAssertEqual(run(jolts([100, 140], size: 2.0)), [.watchTap2])           // the arm still: a tap on the watch
    }

    func testWatchTap3() {
        XCTAssertEqual(run(jolts([100, 125, 150], size: 1.0)), [.watchTap3])
    }

    func testPalmUpBack() {
        let flip = samples(4) { dt, s in
            if dt >= 1.0 && dt < 1.2 { s.gz = -1 + 10 * (dt - 1.0) }               // turning over
            else if dt >= 1.2 && dt < 1.6 { s.gz = 1 }                              // palm up
            else if dt >= 1.6 && dt < 1.8 { s.gz = 1 - 10 * (dt - 1.6) }           // and back
        }
        XCTAssertEqual(run(flip), [.palmUpBack])
        let stay = samples(4) { dt, s in
            if dt >= 1.0 && dt < 1.2 { s.gz = -1 + 10 * (dt - 1.0) } else if dt >= 1.2 { s.gz = 1 }
        }
        XCTAssertEqual(run(stay), [])
    }

    func testQuickPinch2() {
        let d = GestureDetector()
        d.quickPinch2 = true
        var hits: [GestureHit] = []
        for s in jolts([100, 125, 150], size: 0.12) { if let h = d.feed(s) { hits.append(h) } }
        XCTAssertEqual(hits.map(\.kind), [.pinch2])                                 // a third jolt does not make it x3
        XCTAssertLessThan(hits[0].t, 1.25 + 0.15)                                    // decided right after the 2nd pinch
    }

    func testPinchThenMovingAwayStillCounts() {
        let s = samples(3) { dt, s in
            let n = Int((dt * 100).rounded())
            if n == 100 || n == 125 { s.az = 0.12 }
            if n >= 160 { s.rx = 2 }                                              // lowering the arm right after
        }
        XCTAssertEqual(run(s).first, .pinch2)
    }

    func testPinchWhileMovingIsNothing() {
        let s = samples(3) { dt, s in
            s.rx = 1.5 * sin(2 * .pi * dt)                                       // the arm turning meanwhile
            let n = Int((dt * 100).rounded())
            if n == 100 || n == 125 { s.az = 0.12 }
        }
        XCTAssertFalse(run(s).contains(.pinch2))
    }

    func testFlick() {
        let s = samples(1) + samples(0.25, from: 1) { dt, s in s.rx = 5 * sin(2 * .pi * 4 * dt) } + samples(1, from: 1.25)
        XCTAssertEqual(run(s), [.flick])
    }

    func testTwist2() {
        let s = samples(2) { dt, s in s.rx = 2.5 * sin(2 * .pi * 1.5 * dt) }
        XCTAssertEqual(run(s), [.twist2])
    }

    func testTiltHold() {
        let s = samples(1) + samples(1, from: 1) { _, s in s.gy = 0.8; s.gz = -0.6 } + samples(1, from: 2)
        XCTAssertEqual(run(s), [.tiltHold])
        // tilted too long: nothing
        let long = samples(1) + samples(3, from: 1) { _, s in s.gy = 0.8; s.gz = -0.6 } + samples(1, from: 4)
        XCTAssertEqual(run(long), [])
    }

    func testSmallCircles() {
        let s = samples(4.5) { dt, s in
            s.ry = 0.9 * cos(2 * .pi * 0.5 * dt)
            s.rz = 0.9 * sin(2 * .pi * 0.5 * dt)
        }
        XCTAssertEqual(run(s), [.smallCircles])
    }

    func testNudge2() {
        let s = samples(1.2) { dt, s in s.ax = 0.5 * sin(2 * .pi * 2.5 * dt) }
        XCTAssertEqual(run(s), [.nudge2])
    }

    func testSmallShake() {
        let s = samples(1.5) { dt, s in s.ay = 0.5 * sin(2 * .pi * 3 * dt) }
        XCTAssertEqual(run(s), [.smallShake])
    }

    func testWalkingSwingIsNothing() {
        let s = samples(20) { dt, s in
            s.ax = 0.6 * sin(2 * .pi * 0.9 * dt)
            s.ay = 0.4 * sin(2 * .pi * 1.8 * dt)
            s.ry = 1.5 * sin(2 * .pi * 0.9 * dt)
        }
        XCTAssertEqual(run(s, walking: true), [])
    }

    func testHitCodeRoundTrip() {
        let h = GestureHit(kind: .pinch2, t: 1795870117.25, score: 2.5)
        XCTAssertEqual(GestureHit(code: h.code), h)
        XCTAssertNil(GestureHit(code: "nope|1|2"))
    }

    func testTurnedSampleFlipsXAndY() {
        let s = GestureSample(t: 0, ax: 1, ay: 2, az: 3, gx: -1, gy: 0, gz: 0, rx: 4, ry: 5, rz: 6).turned()
        XCTAssertEqual([s.ax, s.ay, s.az, s.gx, s.rx, s.ry, s.rz], [-1, -2, 3, 1, -4, -5, 6])
    }
}
