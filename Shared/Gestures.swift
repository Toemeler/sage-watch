import Foundation

/// Gesture lab (test build): small, quiet gestures you would not make by accident, detected on the watch from
/// 100 Hz device motion, to try them out as switches (lamps off, ...). They work with the screen off. Each one is
/// rated on the iPhone: did it fire when you did it, and did it fire when you did not.
///
/// Axes as on a watch worn on the left wrist with the crown on the right: x along the forearm towards the hand,
/// y across the wrist in the face's plane, z out of the face. The watch turns its samples into this frame when it is
/// worn the other way round.
enum GestureKind: String, CaseIterable, Identifiable {
    case systemDoubleTap
    case pinch2
    case pinch3
    case snap
    case watchTap2
    case watchTap3
    case clap2
    case knock2
    case palmUpBack
    case flick
    case twist2
    case tiltHold
    case smallCircles
    case nudge2
    case smallShake

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemDoubleTap: return "Apple double tap"
        case .pinch2: return "Pinch ×2"
        case .pinch3: return "Pinch ×3"
        case .snap: return "Finger snap"
        case .watchTap2: return "Tap watch ×2"
        case .watchTap3: return "Tap watch ×3"
        case .clap2: return "Clap ×2"
        case .knock2: return "Knock ×2"
        case .palmUpBack: return "Palm up & back"
        case .flick: return "Wrist flick"
        case .twist2: return "Small twist ×2"
        case .tiltHold: return "Tilt, hold, back"
        case .smallCircles: return "Small circles"
        case .nudge2: return "Nudge ×2"
        case .smallShake: return "Small shake"
        }
    }

    /// how to do it
    var how: String {
        switch self {
        case .systemDoubleTap:
            return "Apple's own: thumb and index finger together twice. Only while the screen is on and shows the app (for comparison)."
        case .pinch2:
            return "Our own pinch, screen off too: keep the arm still, tap thumb and index finger together twice, firmly."
        case .pinch3:
            return "Arm still, pinch three times in a row."
        case .snap:
            return "Arm still, snap your fingers once."
        case .watchTap2:
            return "Tap the watch glass or case twice with a finger of the other hand."
        case .watchTap3:
            return "Tap the watch glass or case three times with a finger of the other hand."
        case .clap2:
            return "Clap your hands twice (or slap your thigh twice with the watch hand)."
        case .knock2:
            return "Knock twice on a table or door with the watch hand, like knocking on a door."
        case .palmUpBack:
            return "Watch face up, turn the hand palm up and straight back within a second."
        case .flick:
            return "Arm still, then one quick small flick of the wrist (turn out and straight back), then still again."
        case .twist2:
            return "Gently turn the wrist back and forth twice (about 20°, not fast)."
        case .tiltHold:
            return "Arm in front, face up: tilt the wrist sideways (thumb up), hold still half a second, tilt back."
        case .smallCircles:
            return "Draw two small circles with the hand (a few cm, about 2 s each)."
        case .nudge2:
            return "Push the hand a little forward and back twice, quickly, like a tiny poke."
        case .smallShake:
            return "Shake the hand slightly side to side 3 times (small, quick)."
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


/// All motion gestures; feed it every sample (100 Hz), it reports at most one gesture at a time.
final class GestureDetector {
    /// set from motion activity: walking or running (the moving gestures pause meanwhile)
    var walking = false
    /// pinch x2 decided at the second pinch (0.1 s after it) instead of waiting 0.5 s for a third: faster, and a
    /// stray third jolt cannot turn it into pinch x3 (which is then never reported). On while pinch x2 switches the lamp.
    var quickPinch2 = false
    /// after any gesture, nothing for this long
    let refractory = 1.0
    private var quietUntil = -Double.infinity

    // taps (pinch, snap, tap on the watch): short jolts of the acceleration while the arm is still
    private var prev: GestureSample?
    private var noise = 0.005
    private var tapStart: Double?
    private var tapPeak = 0.0
    private var taps: [(t: Double, peak: Double)] = []
    private var busySince: Double?
    /// moments the arm was moving (not just a jolt), the last 3 s
    private var moves: [Double] = []
    // big jolts (clap, knock): the arm may move, and must have moved just before
    private var bigJolts: [(t: Double, peak: Double, z: Double)] = []
    // palm up and back
    private var pubUpSince: Double?
    private var pubUpEnd = -Double.infinity
    private var pubUpLen = 0.0
    private var pubFlip: Double?
    // flick
    private var flickLobes = LobeCounter(threshold: 3.5, maxPause: 0.3)
    private var rotCalmSince: Double?
    private var flickReadyFrom: Double?
    private var flickCalm: Double?
    private var flickSign = 0.0
    // twist x2
    private var twist = LobeCounter(threshold: 1.2, maxPause: 0.6)
    private var twistMaxAccel = 0.0
    // tilt, hold, back
    private var faceUpSince: Double?
    private var faceUpLast = -Double.infinity
    private var faceUpLong = false
    private var tiltSince: Double?
    private var tiltHeldAt: Double?
    // small circles
    private var circleAngle = 0.0
    private var circleLast: Double?
    private var circleStart = 0.0
    private var circleLow = 0.0
    // nudge x2, small shake
    private var nudge = LobeCounter(threshold: 0.25, maxPause: 0.35)
    private var nudgeMax = 0.0
    private var shake = LobeCounter(threshold: 0.25, maxPause: 0.3)
    private var shakeMax = 0.0

    func feed(_ s: GestureSample) -> GestureHit? {
        let tap = taps(s)          // first: it keeps track of the arm moving
        let hits = [
            jolts(s), tap, palmUpBack(s), flick(s), tiltHold(s), nudge2(s), smallShake(s), twist2(s), smallCircles(s)
        ].compactMap { $0 }
        prev = s
        guard s.t >= quietUntil, let hit = hits.first else { return nil }
        quietUntil = s.t + refractory
        resetAll()
        return hit
    }

    func resetAll() {
        bigJolts = []
        pubFlip = nil
        taps = []
        tapStart = nil
        flickLobes.reset()
        flickReadyFrom = nil
        flickCalm = nil
        twist.reset()
        twistMaxAccel = 0
        tiltSince = nil
        tiltHeldAt = nil
        circleAngle = 0
        circleLast = nil
        nudge.reset()
        nudgeMax = 0
        shake.reset()
        shakeMax = 0
    }

    // MARK: taps

    /// jolts shorter than 120 ms (jerk over 5x the resting noise), the arm still from 0.3 s before the first until
    /// just after the last (moving the arm away afterwards is fine); 0.5 s after the last one: 1 strong = snap,
    /// 2 = pinch x2 (2 very strong = tap on the watch), 3 = pinch x3
    private func taps(_ s: GestureSample) -> GestureHit? {
        guard let p = prev else { return nil }
        let dx = s.ax - p.ax, dy = s.ay - p.ay, dz = s.az - p.az
        let j = (dx * dx + dy * dy + dz * dz).squareRoot()
        let threshold = Swift.max(0.025, 5 * noise)

        // the arm moving (not just a jolt): more than 80 ms of rotation or acceleration
        if s.rotation > 0.7 || s.accel > 0.2 {
            let since = busySince ?? s.t
            busySince = since
            if s.t - since > 0.08 { moved(s.t) }
        } else {
            busySince = nil
        }

        if let start = tapStart {
            tapPeak = Swift.max(tapPeak, j)
            if j < threshold * 0.5 {
                tapStart = nil
                if s.t - start > 0.12 {
                    taps = []                                   // a push, not a tap
                    moved(s.t)
                } else if let last = taps.last, start - last.t < 0.1 {
                    taps[taps.count - 1].peak = Swift.max(last.peak, tapPeak)   // ringing of the same tap
                } else {
                    taps.append((start, tapPeak))
                }
            }
        } else if j > threshold {
            tapStart = s.t
            tapPeak = j
        } else if s.rotation < 0.7 && s.accel < 0.2 {
            noise = noise * 0.995 + j * 0.005
        }

        guard let first = taps.first, let last = taps.last, tapStart == nil else { return nil }
        let quick = quickPinch2 && taps.count == 2 && s.t - last.t > 0.1
        guard quick || s.t - last.t > 0.5 else { return nil }
        let found = taps
        taps = []
        // still from 0.3 s before the first tap until just after the last
        guard !moves.contains(where: { $0 >= first.t - 0.3 && $0 <= last.t + 0.1 }) else { return nil }
        for i in found.indices.dropFirst() {
            let gap = found[i].t - found[i - 1].t
            if gap < 0.1 || gap > 0.5 { return nil }
        }
        let strongest = found.map(\.peak).max() ?? 0
        switch found.count {
        case 1: return strongest >= 0.35 ? GestureHit(kind: .snap, t: s.t, score: strongest) : nil
        case 2: return GestureHit(kind: strongest < 0.8 ? .pinch2 : .watchTap2, t: s.t, score: strongest)
        case 3: return GestureHit(kind: strongest < 0.8 ? .pinch3 : .watchTap3, t: s.t, score: strongest)
        default: return nil
        }
    }

    /// two big jolts (over 1.2 g in 10 ms) 0.15-0.7 s apart, the arm moving just before (hands coming together, the
    /// fist swinging): along the face's normal = a clap (or a slap), else a knock. 0.5 s after the last one.
    private func jolts(_ s: GestureSample) -> GestureHit? {
        guard let p = prev else { return nil }
        if walking { bigJolts = []; return nil }
        let dx = s.ax - p.ax, dy = s.ay - p.ay, dz = s.az - p.az
        let j = (dx * dx + dy * dy + dz * dz).squareRoot()
        if j > 1.2 {
            if let last = bigJolts.last, s.t - last.t < 0.1 {
                if j > last.peak { bigJolts[bigJolts.count - 1].peak = j; bigJolts[bigJolts.count - 1].z = abs(dz) / j }
            } else {
                bigJolts.append((s.t, j, abs(dz) / j))
            }
        }
        guard let first = bigJolts.first, let last = bigJolts.last, s.t - last.t > 0.5 else { return nil }
        let found = bigJolts
        bigJolts = []
        guard found.count == 2 else { return nil }
        let gap = last.t - first.t
        guard gap >= 0.15, gap <= 0.7 else { return nil }
        // a tap on the still watch is not this
        guard moves.contains(where: { $0 >= first.t - 0.6 && $0 <= last.t }) else { return nil }
        let z = (found[0].z + found[1].z) / 2
        let score = Swift.min(found[0].peak, found[1].peak)
        return GestureHit(kind: z >= 0.6 ? .clap2 : .knock2, t: s.t, score: score)
    }

    /// face up for 0.4 s, palm up (face down) within 0.6 s, face up again within 1 s
    private func palmUpBack(_ s: GestureSample) -> GestureHit? {
        if walking { pubFlip = nil; return nil }
        if s.gz < -0.7 {
            if pubUpSince == nil || s.t - pubUpEnd > 0.05 { pubUpSince = s.t }
            pubUpEnd = s.t
            pubUpLen = s.t - (pubUpSince ?? s.t)
            if let f = pubFlip {
                pubFlip = nil
                if s.t - f <= 1.0 { return GestureHit(kind: .palmUpBack, t: s.t, score: s.t - f) }
            }
        } else if s.gz > 0.6 {
            if pubFlip == nil, s.t - pubUpEnd <= 0.6, pubUpLen >= 0.4 {
                pubFlip = s.t
                pubUpLen = 0
            }
        }
        if let f = pubFlip, s.t - f > 1.0 { pubFlip = nil }       // stayed palm up: not it
        return nil
    }

    private func moved(_ t: Double) {
        if let last = moves.last, t - last < 0.02 { return }
        moves.append(t)
        if let first = moves.first, t - first > 3 { moves.removeAll { t - $0 > 3 } }
    }

    // MARK: rotations

    /// still, then one fast turn out and back (2 lobes over 3.5 rad/s within 0.35 s), then still
    private func flick(_ s: GestureSample) -> GestureHit? {
        if flickLobes.count == 0 {
            if s.rotation < 0.7 && s.accel < 0.3 {
                let since = rotCalmSince ?? s.t
                rotCalmSince = since
                if s.t - since >= 0.4 { flickReadyFrom = s.t }
            } else if abs(s.rx) < 3.5 {
                rotCalmSince = nil
                if let r = flickReadyFrom, s.t - r > 0.15 { flickReadyFrom = nil }
            }
            guard flickReadyFrom != nil else { return nil }
        }
        if flickLobes.count < 2 {
            if flickLobes.feed(s.rx, at: s.t) && flickLobes.count == 1 { flickSign = s.rx > 0 ? 1 : -1 }
        }
        guard flickLobes.count > 0 else { return nil }
        let first = flickLobes.times.first ?? s.t
        // after the turn back: turning out again means it was more than one flick
        let again = flickLobes.count == 2 && s.rx * flickSign > 2.5
        if again || s.t - first > 0.8 || (flickLobes.count == 1 && s.t - first > 0.35) {
            flickLobes.reset()
            flickReadyFrom = nil
            flickCalm = nil
            rotCalmSince = nil
            return nil
        }
        guard flickLobes.count == 2 else { return nil }
        if abs(s.rx) < 1 && s.rotation < 1.2 {
            let calm = flickCalm ?? s.t
            flickCalm = calm
            if s.t - calm >= 0.25 {
                let score = flickLobes.meanPeak
                flickLobes.reset()
                flickReadyFrom = nil
                flickCalm = nil
                rotCalmSince = nil
                return GestureHit(kind: .flick, t: s.t, score: score)
            }
        } else {
            flickCalm = nil
        }
        return nil
    }

    /// 4 alternating gentle turns of the forearm (1.2-6 rad/s) within 2 s, the arm otherwise calm
    private func twist2(_ s: GestureSample) -> GestureHit? {
        if walking { twist.reset(); return nil }
        let started = twist.feed(s.rx, at: s.t)
        if twist.count == 0 { twistMaxAccel = 0; return nil }
        if started && twist.count == 1 { twistMaxAccel = 0 }
        twistMaxAccel = Swift.max(twistMaxAccel, s.accel)
        guard twist.count >= 4 else { return nil }
        defer { twist.reset() }
        guard twist.span <= 2, (twist.peaks.max() ?? 0) < 6, twistMaxAccel < 0.5 else { return nil }
        return GestureHit(kind: .twist2, t: s.t, score: twist.meanPeak)
    }

    /// face up (0.5 s), tilted sideways and still (0.5 s), face up again within 1.5 s
    private func tiltHold(_ s: GestureSample) -> GestureHit? {
        let faceUp = s.gz < -0.8
        let tilted = abs(s.gy) > 0.6 && s.gz > -0.75 && s.gz < 0.3
        if faceUp {
            var hit: GestureHit?
            if let held = tiltHeldAt {
                tiltHeldAt = nil
                if s.t - held <= 1.5 { hit = GestureHit(kind: .tiltHold, t: s.t, score: s.t - held) }
            }
            if faceUpSince == nil || s.t - faceUpLast > 0.05 { faceUpSince = s.t }
            faceUpLast = s.t
            faceUpLong = s.t - (faceUpSince ?? s.t) >= 0.5
            tiltSince = nil
            return hit
        }
        if let held = tiltHeldAt {
            if s.t - held > 1.5 {
                // held too long: not this gesture; starts over only from face up
                tiltHeldAt = nil
                tiltSince = nil
                faceUpLong = false
            }
            return nil
        }
        guard tilted else { tiltSince = nil; return nil }
        guard let since = tiltSince else {
            // the tilt must start from a calm face-up, left at most 1 s ago
            if faceUpLong && s.t - faceUpLast <= 1 { tiltSince = s.t }
            return nil
        }
        if s.rotation > 0.5 || s.accel > 0.2 { tiltSince = s.t; return nil }
        if s.t - since >= 0.5 { tiltHeldAt = s.t }
        return nil
    }

    /// the turning axis across the forearm goes round about twice (over 0.6 rad/s), the arm otherwise calm, within 5 s
    private func smallCircles(_ s: GestureSample) -> GestureHit? {
        let m = (s.ry * s.ry + s.rz * s.rz).squareRoot()
        if m < 0.6 || s.accel > 0.5 {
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
        if abs(d) > .pi / 3 { circleAngle = 0; circleStart = s.t; return nil }
        if circleAngle != 0 && (d > 0) != (circleAngle > 0) && abs(d) > 0.03 { circleAngle = 0; circleStart = s.t }
        circleAngle += d
        if s.t - circleStart > 5 { circleAngle = 0; circleStart = s.t }
        guard abs(circleAngle) >= 2 * .pi * 1.8 else { return nil }
        let turns = abs(circleAngle) / (2 * .pi)
        circleAngle = 0
        circleLast = nil
        return GestureHit(kind: .smallCircles, t: s.t, score: turns)
    }

    // MARK: small pushes

    /// 4 alternating pushes along the forearm (0.25-1.2 g) within 1 s, little rotation
    private func nudge2(_ s: GestureSample) -> GestureHit? {
        if walking { nudge.reset(); return nil }
        let started = nudge.feed(s.ax, at: s.t)
        if nudge.count == 0 { return nil }
        if started && nudge.count == 1 { nudgeMax = 0 }
        nudgeMax = Swift.max(nudgeMax, s.rotation)
        guard nudge.count >= 4 else { return nil }
        defer { nudge.reset() }
        guard nudge.span <= 1, (nudge.peaks.max() ?? 0) < 1.2, nudgeMax < 2 else { return nil }
        return GestureHit(kind: .nudge2, t: s.t, score: nudge.meanPeak)
    }

    /// 6 alternating pushes across the wrist (0.25-1.2 g) within 1.5 s
    private func smallShake(_ s: GestureSample) -> GestureHit? {
        if walking { shake.reset(); return nil }
        let started = shake.feed(s.ay, at: s.t)
        if shake.count == 0 { return nil }
        if started && shake.count == 1 { shakeMax = 0 }
        shakeMax = Swift.max(shakeMax, abs(s.ax))
        guard shake.count >= 6 else { return nil }
        defer { shake.reset() }
        guard shake.span <= 1.5, (shake.peaks.max() ?? 0) < 1.2 else { return nil }
        return GestureHit(kind: .smallShake, t: s.t, score: shake.meanPeak)
    }
}
