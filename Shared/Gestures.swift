import Foundation

/// Gesture lab (test build): arm gestures you would not make by accident, detected on the watch from 50 Hz device
/// motion, to try them out as switches (lamps off, ...). Each one is rated on the iPhone: did it fire when you did it,
/// and did it fire when you did not.
///
/// Axes as on a watch worn on the left wrist with the crown on the right: x along the forearm towards the hand,
/// y across the wrist in the face's plane, z out of the face. The watch turns its samples into this frame when it is
/// worn the other way round.
enum GestureKind: String, CaseIterable, Identifiable {
    case systemDoubleTap
    case twistShake
    case doubleKnock
    case palmFlip
    case armUp
    case doublePunch
    case circles
    case doubleChop
    case pointTwist
    case armShake

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemDoubleTap: return "Double tap (pinch)"
        case .twistShake: return "Twist shake"
        case .doubleKnock: return "Double knock"
        case .palmFlip: return "Palm flip x2"
        case .armUp: return "Arm up, hold"
        case .doublePunch: return "Double punch"
        case .circles: return "Two circles"
        case .doubleChop: return "Double chop"
        case .pointTwist: return "Point + twist"
        case .armShake: return "Arm shake"
        }
    }

    /// how to do it
    var how: String {
        switch self {
        case .systemDoubleTap:
            return "Apple's double tap: tap index finger and thumb together twice. Only while the watch screen is on and shows the app."
        case .twistShake:
            return "Turn the wrist fast back and forth 3 times, like shaking a stuck doorknob (5 quick turns)."
        case .doubleKnock:
            return "Hold still, then knock twice on a table with the knuckles of the watch hand (knock-knock)."
        case .palmFlip:
            return "Arm in front, palm down: flip palm up, down, up, down within about 2 s."
        case .armUp:
            return "Stretch the watch arm straight up to the ceiling and hold it still for about 1 s."
        case .doublePunch:
            return "Arm level: punch forward twice fast (punch-punch), stopping hard each time."
        case .circles:
            return "Arm stretched: draw two big circles in the air with the hand, about 1 s per circle."
        case .doubleChop:
            return "Two sharp karate chops downward with the watch hand, stopping hard each time."
        case .pointTwist:
            return "Point the arm level at something, hold still for half a second, then turn the wrist once and back."
        case .armShake:
            return "Shake the whole forearm hard, like a cocktail shaker, for about a second."
        }
    }
}

/// One device-motion sample (user acceleration and gravity in g, rotation rate in rad/s).
struct GestureSample {
    var t: Double
    var ax = 0.0, ay = 0.0, az = 0.0
    var gx = 0.0, gy = 0.0, gz = -1.0
    var rx = 0.0, ry = 0.0, rz = 0.0

    var accel: Double { (ax * ax + ay * ay + az * az).squareRoot() }
    var rotation: Double { (rx * rx + ry * ry + rz * rz).squareRoot() }
    /// user acceleration along gravity (positive: towards the ground)
    var vertical: Double {
        let n = Swift.max((gx * gx + gy * gy + gz * gz).squareRoot(), 1e-6)
        return (ax * gx + ay * gy + az * gz) / n
    }

    /// the same motion as seen by a watch on the left wrist with the crown on the right (a 180° turn about z)
    func turned() -> GestureSample {
        GestureSample(t: t, ax: -ax, ay: -ay, az: az, gx: -gx, gy: -gy, gz: gz, rx: -rx, ry: -ry, rz: rz)
    }
}

struct GestureHit: Equatable {
    let kind: GestureKind
    let t: Double
    /// how strongly it was made (the detector's own measure, for comparing tries)
    let score: Double

    /// "kind|t|score", for the snapshot
    var code: String { "\(kind.rawValue)|\(String(format: "%.3f", t))|\(String(format: "%.2f", score))" }

    init(kind: GestureKind, t: Double, score: Double) {
        self.kind = kind
        self.t = t
        self.score = score
    }

    init?(code: String) {
        let p = code.split(separator: "|")
        guard p.count == 3, let k = GestureKind(rawValue: String(p[0])), let t = Double(p[1]), let s = Double(p[2]) else { return nil }
        self.init(kind: k, t: t, score: s)
    }
}

/// Alternating lobes of one signal: |value| above `threshold`, each with the other sign than the one before.
struct LobeCounter {
    let threshold: Double
    /// a pause this long starts over
    let maxPause: Double
    private(set) var times: [Double] = []
    private(set) var peaks: [Double] = []
    private var sign = 0

    init(threshold: Double, maxPause: Double) {
        self.threshold = threshold
        self.maxPause = maxPause
    }

    /// true when a new lobe started
    mutating func feed(_ v: Double, at t: Double) -> Bool {
        if let last = times.last, t - last > maxPause { reset() }
        guard abs(v) > threshold else { return false }
        let s = v > 0 ? 1 : -1
        if s == sign {
            if let i = peaks.indices.last { peaks[i] = Swift.max(peaks[i], abs(v)) }
            return false
        }
        sign = s
        times.append(t)
        peaks.append(abs(v))
        return true
    }

    mutating func reset() {
        times = []
        peaks = []
        sign = 0
    }

    var count: Int { times.count }
    var span: Double { (times.last ?? 0) - (times.first ?? 0) }
    var meanPeak: Double { peaks.isEmpty ? 0 : peaks.reduce(0, +) / Double(peaks.count) }
}

/// All motion gestures; feed it every sample, it reports at most one gesture at a time.
final class GestureDetector {
    /// set from motion activity: walking or running (the shaking gestures pause meanwhile)
    var walking = false
    /// after any gesture, nothing for this long
    let refractory = 1.2
    private var quietUntil = -Double.infinity

    // twist shake
    private var twist = LobeCounter(threshold: 5, maxPause: 0.45)
    // double knock
    private var knockSpikeStart: Double?
    private var knockSpikePeak = 0.0
    private var knocks: [(t: Double, peak: Double)] = []
    private var lastBusy = -Double.infinity          // last time |a| > 0.4 g outside a knock
    // palm flip
    private var faceUp: Bool?
    private var flips: [Double] = []
    // arm up
    private var upSince: Double?
    private var upLatched = false
    // double punch
    private var punch = LobeCounter(threshold: 1.5, maxPause: 0.4)
    // circles
    private var circleAngle = 0.0
    private var circleLast: Double?
    private var circleStart = 0.0
    private var circleLow = 0.0                      // since when the rotation is too slow
    private var circleT = 0.0
    // double chop
    private var chop = LobeCounter(threshold: 1.5, maxPause: 0.4)
    // point + twist
    private var stillSince: Double?
    private var armedAt: Double?
    private var pointTwist = LobeCounter(threshold: 4, maxPause: 0.6)
    private var pointCalm: Double?
    // arm shake
    private var shakePeaks: [Double] = []
    private var shakeHigh = false
    private var shakeMax = 0.0

    func feed(_ s: GestureSample) -> GestureHit? {
        let hits = [
            twistShake(s), doubleKnock(s), palmFlip(s), armUp(s), doublePunch(s),
            circles(s), doubleChop(s), pointAndTwist(s), armShake(s)
        ].compactMap { $0 }
        guard s.t >= quietUntil, let hit = hits.first else { return nil }
        quietUntil = s.t + refractory
        resetAll()
        return hit
    }

    func resetAll() {
        twist.reset()
        knocks = []
        flips = []
        punch.reset()
        circleAngle = 0
        circleLast = nil
        chop.reset()
        armedAt = nil
        pointTwist.reset()
        pointCalm = nil
        shakePeaks = []
    }

    // MARK: detectors (each sees every sample)

    /// ≥5 alternating forearm turns faster than 5 rad/s within 1.5 s
    private func twistShake(_ s: GestureSample) -> GestureHit? {
        _ = twist.feed(s.rx, at: s.t)
        guard twist.count >= 5, twist.span <= 1.5 else {
            if twist.count >= 5 { twist.reset() }
            return nil
        }
        let score = twist.meanPeak
        twist.reset()
        return GestureHit(kind: .twistShake, t: s.t, score: score)
    }

    /// two short spikes over 1.2 g, 0.1-0.6 s apart, with the arm still before the first
    private func doubleKnock(_ s: GestureSample) -> GestureHit? {
        let a = s.accel
        if let start = knockSpikeStart {
            knockSpikePeak = Swift.max(knockSpikePeak, a)
            if a < 0.4 {
                let length = s.t - start
                knockSpikeStart = nil
                if length <= 0.12 {
                    knocks.append((start, knockSpikePeak))
                    knocks.removeAll { start - $0.t > 0.6 }
                    if knocks.count >= 2 {
                        let k = knocks.suffix(2)
                        let first = k.first!, second = k.last!
                        let gap = second.t - first.t
                        knocks = []
                        if gap >= 0.1 && gap <= 0.6 && first.t - lastBusy >= 0.3 {
                            return GestureHit(kind: .doubleKnock, t: s.t, score: Swift.min(first.peak, second.peak))
                        }
                    }
                } else {
                    knocks = []
                    lastBusy = s.t
                }
            } else if s.t - start > 0.12 {
                lastBusy = s.t                       // a long push, not a knock
            }
            return nil
        }
        if a > 1.2 {
            knockSpikeStart = s.t
            knockSpikePeak = a
        } else if a > 0.4 {
            lastBusy = s.t
            if let last = knocks.last, s.t - last.t > 0.15 { knocks = [] }
        }
        return nil
    }

    /// palm down/up/down/up/down: 4 changes of the face's side within 3 s
    private func palmFlip(_ s: GestureSample) -> GestureHit? {
        let side: Bool? = s.gz < -0.5 ? true : (s.gz > 0.5 ? false : nil)
        guard let up = side else { return nil }
        if let last = flips.last, s.t - last > 1.2 { flips = [] }
        if let was = faceUp, was != up {
            flips.append(s.t)
            if flips.count >= 4, let first = flips.first, s.t - first <= 3 {
                let score = Double(flips.count) / Swift.max(s.t - first, 0.1)
                flips = []
                faceUp = up
                return GestureHit(kind: .palmFlip, t: s.t, score: score)
            }
        }
        faceUp = up
        return nil
    }

    /// the forearm points up (gravity along -x), still, for 1 s
    private func armUp(_ s: GestureSample) -> GestureHit? {
        let up = s.gx < -0.85
        if !up || s.accel > 0.25 || s.rotation > 1.5 {
            upSince = nil
            if s.gx > -0.5 { upLatched = false }
            return nil
        }
        if upLatched { return nil }
        let since = upSince ?? s.t
        upSince = since
        guard s.t - since >= 1.0 else { return nil }
        upLatched = true
        upSince = nil
        return GestureHit(kind: .armUp, t: s.t, score: -s.gx)
    }

    /// ≥4 alternating pushes along the forearm over 1.5 g within 1.4 s, the arm about level
    private func doublePunch(_ s: GestureSample) -> GestureHit? {
        if walking { punch.reset(); return nil }
        let started = punch.feed(s.ax, at: s.t)
        if started && punch.count == 1 && abs(s.gx) > 0.6 { punch.reset(); return nil }
        guard punch.count >= 4 else { return nil }
        defer { punch.reset() }
        guard punch.span <= 1.4 else { return nil }
        return GestureHit(kind: .doublePunch, t: s.t, score: punch.meanPeak)
    }

    /// the rotation axis across the forearm turns round twice (the hand draws circles), within 4 s
    private func circles(_ s: GestureSample) -> GestureHit? {
        let m = (s.ry * s.ry + s.rz * s.rz).squareRoot()
        if m < 1.5 {
            if circleLast != nil && s.t - circleLow > 0.3 {
                circleLast = nil
                circleAngle = 0
            }
            return nil
        }
        circleLow = s.t
        let angle = atan2(s.rz, s.ry)
        guard let last = circleLast else {
            circleLast = angle
            circleStart = s.t
            circleAngle = 0
            return nil
        }
        var d = angle - last
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        circleLast = angle
        if abs(d) > .pi / 2 { circleAngle = 0; circleStart = s.t; return nil }   // a jump, not a smooth turn
        // turning the other way: start over from here
        if circleAngle != 0 && (d > 0) != (circleAngle > 0) && abs(d) > 0.05 { circleAngle = 0; circleStart = s.t }
        circleAngle += d
        if s.t - circleStart > 4 { circleAngle = 0; circleStart = s.t }
        guard abs(circleAngle) >= 2 * .pi * 1.6 else { return nil }
        let turns = abs(circleAngle) / (2 * .pi)
        circleAngle = 0
        circleLast = nil
        return GestureHit(kind: .circles, t: s.t, score: turns)
    }

    /// ≥4 alternating up/down jolts over 1.5 g within 1.4 s (two chops and their stops)
    private func doubleChop(_ s: GestureSample) -> GestureHit? {
        if walking { chop.reset(); return nil }
        _ = chop.feed(s.vertical, at: s.t)
        guard chop.count >= 4 else { return nil }
        defer { chop.reset() }
        guard chop.span <= 1.4 else { return nil }
        return GestureHit(kind: .doubleChop, t: s.t, score: chop.meanPeak)
    }

    /// arm level and still for 0.5 s, then exactly one turn of the wrist and back (2 lobes over 4 rad/s), then calm
    private func pointAndTwist(_ s: GestureSample) -> GestureHit? {
        let level = abs(s.gx) < 0.35
        let still = s.accel < 0.15 && s.rotation < 0.8
        if armedAt == nil {
            if level && still {
                let since = stillSince ?? s.t
                stillSince = since
                if s.t - since >= 0.5 { armedAt = s.t }
            } else {
                stillSince = nil
            }
            return nil
        }
        // armed: wait for the twist
        if pointTwist.count == 0 && (s.accel > 0.6 || !level) && abs(s.rx) < 4 {
            armedAt = nil
            stillSince = nil
            return nil
        }
        _ = pointTwist.feed(s.rx, at: s.t)
        if pointTwist.count == 0 { return nil }
        if pointTwist.count > 2 || s.t - (pointTwist.times.first ?? s.t) > 1.2 {
            pointTwist.reset()
            armedAt = nil
            stillSince = nil
            pointCalm = nil
            return nil
        }
        guard pointTwist.count == 2 else { return nil }
        if abs(s.rx) < 1.5 {
            let calm = pointCalm ?? s.t
            pointCalm = calm
            if s.t - calm >= 0.3 {
                let score = pointTwist.meanPeak
                pointTwist.reset()
                armedAt = nil
                stillSince = nil
                pointCalm = nil
                return GestureHit(kind: .pointTwist, t: s.t, score: score)
            }
        } else {
            pointCalm = nil
        }
        return nil
    }

    /// ≥6 jolts over 1.5 g within 1.5 s
    private func armShake(_ s: GestureSample) -> GestureHit? {
        if walking { shakePeaks = []; return nil }
        let a = s.accel
        if !shakeHigh && a > 1.5 {
            shakeHigh = true
            shakePeaks.append(s.t)
            shakePeaks.removeAll { s.t - $0 > 1.5 }
        } else if shakeHigh && a < 0.8 {
            shakeHigh = false
        }
        shakeMax = Swift.max(shakeMax * 0.98, a)
        guard shakePeaks.count >= 6 else { return nil }
        shakePeaks = []
        return GestureHit(kind: .armShake, t: s.t, score: shakeMax)
    }
}
