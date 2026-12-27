import Foundation

/// Apple's spring without overshoot, as a formula: nothing runs, it only says where it is at a moment. It can get a new
/// goal at any time and goes on from where it is, as fast as it is.
struct LightSpring: Equatable {
    private struct Goal: Equatable { var time: Double, to: Double, response: Double }

    private(set) var to: Double
    private var x: Double
    private var v = 0.0
    /// since when it is on its way
    private(set) var from = 0.0
    private var response: Double
    private var later: Goal?

    init(_ x: Double, _ response: Double) {
        self.x = x
        to = x
        self.response = response
    }

    /// `wait`: so long it stays where it is
    mutating func go(_ goal: Double, _ response: Double? = nil, wait: Double = 0, at t: Double) {
        (x, v) = state(at: t)
        from = t + wait
        to = goal
        if let response { self.response = response }
        later = nil
    }

    /// what it does after that
    mutating func then(_ goal: Double, _ response: Double, at t: Double) { later = Goal(time: t, to: goal, response: response) }

    mutating func set(_ goal: Double) { self = LightSpring(goal, response) }

    func at(_ t: Double) -> Double { state(at: t).x }

    /// when it will be so near to its goal
    func arrival(within near: Double, after t: Double) -> Double {
        var at = t
        while at < t + 2, abs(self.at(at) - to) >= near { at += 1.0 / 60 }
        return at
    }

    private func state(at t: Double) -> (x: Double, v: Double) {
        if let l = later, t >= l.time {
            var next = self
            next.later = nil
            next.go(l.to, l.response, at: l.time)
            return next.state(at: t)
        }
        let dt = t - from, w = 2 * Double.pi / response, a = x - to
        if dt <= 0 { return (x, v) }
        let b = v + w * a, e = exp(-w * dt)
        let place = to + (a + b * dt) * e, speed = (v - w * b * dt) * e
        return abs(place - to) < 5e-4 && abs(speed) < 5e-3 ? (to, 0) : (place, speed)
    }
}

/// Everything in the light mode that moves. The screen sets the goals, the engine asks for each picture where things are.
struct LightMotion: Equatable {
    private typealias L = LightDesign

    struct Dot: Equatable {
        var tint: [Double]
        var seen = LightSpring(0, LightDesign.come)
        var ring = LightSpring(0, LightDesign.ringMove)
        var press = LightSpring(0, LightDesign.press)
    }

    /// 0 = the plain face, 1 = the time is small
    var open = LightSpring(0, L.open)
    /// the switch
    var seen = LightSpring(0, L.come)
    /// 0 = nobody knows what the lamp does: the knob is one wide drop of glass
    var known = LightSpring(0, L.knobMove)
    var knob = LightSpring(0, L.knobMove)
    var lit = LightSpring(0, L.colourMove)
    var level = LightSpring(L.firstLevel, L.levelMove)
    var press = LightSpring(0, L.press)
    var bar = LightSpring(0, L.barFade)
    /// the light around the switch: how bright the lamp has said it is
    var shine = LightSpring(0, L.lampMove)
    var colour: [LightSpring]
    var halo: [LightSpring]
    var dots: [Dot]
    /// since when the knob glides
    var swelled = -Double.infinity
    /// since when the lamp is being waited for
    private(set) var waiting: Double?
    private var patience = L.patienceFirst
    /// the rest of the fog when nothing is waited for any more
    private var fog = LightSpring(0, L.fogGone)

    init(colour: [Double], dots: [[Double]]) {
        self.colour = colour.map { LightSpring($0, LightDesign.colourMove) }
        halo = colour.map { LightSpring($0, LightDesign.lampMove) }
        self.dots = dots.map { Dot(tint: $0) }
    }

    func visible(at t: Double) -> Bool { open.to > 0 || open.at(t) > 0 || seen.at(t) > 0 }

    /// Apple's keyframes: the knob grows, stays and shrinks once while it glides. Under the finger it stays large.
    func grown(at t: Double) -> Double {
        let pressed = press.at(t), part = (t - swelled) / L.swellTime
        guard part >= 0, part < 1 else { return pressed }
        let up = L.swellKeys[0], stay = L.swellKeys[1], end = L.swellKeys[2]
        let q = Self.easeOut(part) * (up + stay + end)
        func soft(_ s: Double) -> Double { s * s * (3 - 2 * s) }
        return max(pressed, q < up ? soft(q / up) : q < up + stay ? 1 : 1 - soft((q - up - stay) / end))
    }

    /// While the lamp is late the knob fogs up and clears again, slowly. When the answer is there, or something new is asked,
    /// the fog goes away from where it is.
    func milky(at t: Double) -> Double { 1 - L.clear * (1 - (breath(at: t) ?? fog.at(t))) }

    private func breath(at t: Double) -> Double? {
        guard let waiting, t - waiting > patience else { return nil }
        return L.breath[0] * (0.5 - 0.5 * cos(Double.pi * (t - waiting - patience) / L.breath[1]))
    }

    /// since when the lamp is being waited for (nil: not any more), and how long that is normal
    mutating func wait(since start: Double?, _ normal: Double, at t: Double) {
        let late = breath(at: t)
        waiting = start
        patience = normal
        if let late, breath(at: t) == nil {
            fog.set(late)
            fog.go(0, at: t)
        }
    }

    private static func easeOut(_ x: Double) -> Double {
        var lo = 0.0, hi = 1.0
        func value(_ a: Double, _ m: Double) -> Double { 3 * (1 - m) * m * m * a + m * m * m }
        for _ in 0..<20 {
            let m = (lo + hi) / 2
            if value(0.58, m) < x { lo = m } else { hi = m }
        }
        return value(1, (lo + hi) / 2)
    }
}
