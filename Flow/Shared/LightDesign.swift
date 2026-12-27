import Foundation

/// All numbers of the light mode, with the names they have in the original ("light" in design.json). Seconds, points, 0...1.
enum LightDesign {
    // coming and going
    static let open = 0.38
    static let come = 0.28
    static let dotsAfter = 0.1
    static let switchAfter = 0.2
    static let next = 0.02
    static let leave = 0.16
    static let digitsAfter = 0.1
    static let away = 8.0
    /// size of the switch and the colours before they are there
    static let small = 0.8

    // the small time: size, right edge, upper edge, width of its rim, how milky
    static let time = [0.3, 14, 13, 0.75, 0.45]
    static let timeTap = [74.0, 72]

    // the switch: middle, size. The knob: size, room around it
    static let `switch` = [81, 109, 119, 52.5]
    static let knob = [66.5, 43.75, 4.375]
    static let knobMove = 0.47
    static let knobRim = [1.5, 0.3, 0.3]
    static let calm = [0.3, 0.55]
    static let core = [0.75, 0.5, 0.9, 0.9]
    /// the knob grows while it glides
    static let swell = 1.1
    static let swellTime = 0.47
    static let swellKeys = [0.27, 0.1052, 0.2948]
    static let press = 0.25
    static let pressIn = 0.08
    /// 1 = clear glass, 0 = white
    static let clear = 1.0
    static let swipe = 14.0

    // light and colour
    static let colourMove = 0.3
    static let ringMove = 0.25
    static let rim = 0.75
    static let milk = 0.05
    static let shade = 0.12
    static let glow = [0.36, 0.5]
    static let halo = 0.5
    static let haloDeep = 11.0

    // the row of colours
    static let dotsY = 168.0
    static let dotGap = 40.0
    static let dotSize = 30.0
    static let dotRoom = 7.5
    static let dotEdge = 11.5
    static let ringOut = 3.5

    // the level bar beside the crown
    static let bar = [154, 33.5, 6, 32]
    static let barOn = [-0.14881, 0.7061, 0.2786]
    static let barOff = [0.00409, 0.2267, 0.11538]
    static let barFade = 0.25
    static let barStay = 0.25

    // brightness and crown
    static let levelMove = 0.25
    static let firstLevel = 0.7
    static let darkest = 0.1
    /// the lamp only knows fixed steps
    static let levelStep = 0.05
    static let crownStep = [0.01, 0.04]
    static let crownSpeed = [5.0, 16]
    static let crownRest = 0.35
    /// The real crown, the window only has a wheel: a calm full turn changes so much, a fast one up to four times as much.
    /// It counts as so many clicks of the wheel: calm is up to 0.7 turns a second, fast from 2.3 on.
    static let crownTurn = 0.3
    static let crownClicks = 7.0
    /// so many steps watchOS counts in a full turn (sensitivity "high", measured in the simulator: 215 to 262)
    static let crownSteps = 240.0

    // the lamp
    static let fresh = 30.0
    static let lampMove = 0.6
    static let perMinute = 25
    /// so long after a press it shines
    static let lampLate = 1.0
    /// so long after a press it is asked what it does, until it has done it
    static let lampAsks = [3, 5, 6.2, 7.5]
    /// no answer: the knob fogs, and in the end the red sign
    static let patience = 3.0
    static let patienceFirst = 1.0
    static let lampFails = 5.0
    static let breath = [0.6, 0.9]
    static let fogGone = 0.3
    static let signStay = 3.0
    /// kelvin and the colour it has on the screen
    static let whites = [(2200, 0xFFAE63), (2700, 0xFFC184), (4000, 0xFFE8CF), (5000, 0xFFFFFF), (6500, 0xD3E4FF)]

    // only for the pretended lamp
    static let lampLook = 0.7
    static let lampWakes = 2.0
    static let lampSays = 5.0
    static let lampSlow = 6.0
}

extension LampTint {
    /// how it looks on the screen: red, green, blue, 0...1
    var shown: [Double] {
        func parts(_ c: Int) -> [Double] { [c >> 16, c >> 8 & 255, c & 255].map { Double($0) / 255 } }
        switch self {
        case .colour:
            guard let c = rgb else { return [1, 1, 1] }
            return [c.red, c.green, c.blue].map { Double($0) / 255 }
        case let .white(kelvin):
            let w = LightDesign.whites
            var i = 0
            while i < w.count - 2, kelvin > w[i + 1].0 { i += 1 }
            let t = min(1, max(0, Double(kelvin - w[i].0) / Double(w[i + 1].0 - w[i].0)))
            return zip(parts(w[i].1), parts(w[i + 1].1)).map { $0 + ($1 - $0) * t }
        }
    }
}

/// Where the things are, and what lies under the finger.
enum LightPlaces {
    enum Place: Equatable { case lever, time, dot(Int) }

    private typealias L = LightDesign

    /// size of the colours, distance from one to the next, and their middles
    static func dots(_ n: Int) -> (size: Double, gap: Double, x: [Double]) {
        guard n > 0 else { return (0, 0, []) }
        let gap = min(L.dotGap, (81 - L.dotEdge - L.ringOut + L.dotRoom / 2) / (Double(n) / 2))
        return (min(L.dotSize, gap - L.dotRoom), gap, (0..<n).map { 81 + (Double($0) - Double(n - 1) / 2) * gap })
    }

    static func under(_ x: Double, _ y: Double, colours: Int) -> Place? {
        if abs(x - L.switch[0]) < L.switch[2] / 2 + 8, abs(y - L.switch[1]) < L.switch[3] / 2 + 8 { return .lever }
        let row = dots(colours)
        if abs(y - L.dotsY) <= max(18, row.size / 2 + 6), let i = row.x.firstIndex(where: { abs(x - $0) <= row.gap / 2 }) { return .dot(i) }
        return x > 162 - L.timeTap[0] && y < L.timeTap[1] ? .time : nil
    }

    /// how far the knob goes from the middle to either side
    static var way: Double { (L.switch[2] - L.knob[0] - 2 * L.knob[2]) / 2 }
}
