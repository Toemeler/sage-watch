import Foundation

/// Turns the raw accelerometer (30 readings a second) into the push that moves the light.
struct FlowWrist {
    private(set) var push = V2(0, 0)
    private var before: V2?
    private var level: Float = 0.01
    private var recent: [V2] = []

    mutating func add(x: Double, y: Double) {
        let ax = Float(x), ay = Float(y)
        let raw = V2(3 * ax, ay > 0 ? -2 * ay : -ay)
        let now = V2(min(0.999, max(-0.999, raw.x)), min(0.999, max(-0.999, raw.y)))
        let change = before.map { length(now - $0) } ?? 0
        before = now
        // moving makes it livelier, holding still calms it down
        level = min(1, max(0.01, level + (change >= 0.05 ? 0.05 : -0.02)))
        recent.append(now * level)
        if recent.count > 5 { recent.removeFirst() }
        var sum = V2(0, 0), weights: Float = 0
        for (i, q) in recent.enumerated() {
            let weight = Float(i + 2 + (5 - recent.count))
            sum += q * weight
            weights += weight
        }
        push = sum / max(weights, 1)
    }

    mutating func rest() { self = FlowWrist() }
}

/// Timing curves of the change between awake and always-on.
enum FlowCurve {
    static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, at x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        func value(_ a: Double, _ b: Double, _ t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var lo = 0.0, hi = 1.0
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if value(x1, x2, mid) < x { lo = mid } else { hi = mid }
        }
        return value(y1, y2, (lo + hi) / 2)
    }

    /// a spring from 0 to 1
    static func spring(mass: Double, stiffness: Double, damping: Double, velocity: Double, at t: Double) -> Double {
        if t <= 0 { return 0 }
        let w0 = (stiffness / mass).squareRoot()
        let z = min(0.9999, damping / (2 * (stiffness * mass).squareRoot()))
        let wd = w0 * (1 - z * z).squareRoot()
        let b = (z * w0 - velocity) / wd
        return 1 - exp(-z * w0 * t) * (cos(wd * t) + b * sin(wd * t))
    }

    /// into always-on, one second long (0...1)
    static func sleeping(_ t: Double) -> Float { Float(bezier(0, 0.81, 0.11, 0.83, at: t)) }

    /// the same second for the way of the main blob to the middle
    static func home(_ t: Double) -> Float {
        let h = Float(bezier(0, 0.74, 0.19, 0.74, at: t))
        return h * h * (3 - 2 * h)
    }

    /// how far the last two blobs turn on the way into always-on
    static func turn(_ dimmed: Float) -> Float { (1 - (1 - dimmed) * (1 - dimmed)) * .pi / 4 }

    /// back from always-on: how much of it is left (1...0)
    static func waking(_ t: Double) -> Float { 1 - sleeping(t) }

    static func leaving(_ t: Double) -> Float {
        let h = 1 - Float(bezier(0, 0.74, 0.19, 0.74, at: t))
        return h * h * (3 - 2 * h)
    }

    /// size of the upper and lower row on the way into always-on
    static func shrinking(_ t: Double) -> V2 {
        let a = spring(mass: 1, stiffness: 100, damping: 10, velocity: 5, at: t)
        let b = spring(mass: 1, stiffness: 100, damping: 8, velocity: -5, at: t)
        return V2(Float(1 - 0.05 * a), Float(1 - 0.05 * b))
    }

    /// size of the upper and lower row while waking
    static func rows(_ t: Double) -> V2 {
        let a = spring(mass: 2, stiffness: 161.136, damping: 7.1808, velocity: -5, at: t)
        let b = spring(mass: 2, stiffness: 161.136, damping: 10.7712, velocity: 10, at: t)
        return V2(Float(0.95 + 0.05 * a), Float(0.95 + 0.05 * b))
    }
}

/// Hour and minute as the watch shows them.
struct FlowTime: Hashable {
    var hour: Int
    var minute: Int

    init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    init(_ date: Date, calendar: Calendar = .current, uses24Hours: Bool = FlowTime.localeUses24Hours) {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let h = c.hour ?? 0
        hour = uses24Hours ? h : (h % 12 == 0 ? 12 : h % 12)
        minute = c.minute ?? 0
    }

    static var localeUses24Hours: Bool {
        !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a")
    }
}
