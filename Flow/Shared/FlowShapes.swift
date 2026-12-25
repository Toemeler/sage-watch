import Foundation

typealias V2 = SIMD2<Float>

/// A pen stroke along a centre line.
struct FlowStroke {
    var line: [V2]
    var radius: Float
    var closed: Bool
}

/// One piece of glass. Everything is in points of the 162 x 197 screen, y down.
enum FlowPiece {
    case dot(V2, Float)
    /// closed smooth outline
    case outline([V2])
    /// strokes that melt into one piece
    case strokes([FlowStroke])

    func placed(scale: V2, at origin: V2) -> FlowPiece {
        let radiusScale: Float = (scale.x + scale.y) / 2
        switch self {
        case let .dot(c, r):
            return .dot(c * scale + origin, r * radiusScale)
        case let .outline(p):
            return .outline(p.map { $0 * scale + origin })
        case let .strokes(s):
            return .strokes(s.map { FlowStroke(line: $0.line.map { $0 * scale + origin }, radius: $0.radius * scale.y, closed: $0.closed) })
        }
    }
}

enum FlowStyle: Int, CaseIterable, Codable {
    /// I: dots, bars and half rounds
    case one
    /// II: round pen strokes
    case two

    var name: String { self == .one ? "I" : "II" }
    /// how far the lens reaches (points)
    var lens: Float { self == .one ? 75 : 70 }
}

struct FlowGlyph {
    var pieces: [FlowPiece]
    var width: Float
    /// space before the ink, and from one digit to the next
    var left: Float
    var advance: Float
    /// top of the ink above (-) the capital height
    var top: Float
}

/// Sage's own digits, built from simple shapes. Cell height 76.3 pt at size 104.
enum FlowGlyphs {
    static let size: Float = 104
    static let capHeight: Float = 73.28
    static let height: Double = 76.3

    static func glyph(_ digit: Int, _ style: FlowStyle) -> FlowGlyph {
        style == .one ? one[digit] : two[digit]
    }

    private static let one: [FlowGlyph] = (0...9).map(makeOne)
    private static let two: [FlowGlyph] = (0...9).map(makeTwo)

    // MARK: basic shapes

    private static func super2(_ t: Double, _ n: Double) -> (Double, Double) {
        let c = cos(t), s = sin(t), e = 2 / n
        return (c < 0 ? -pow(-c, e) : pow(c, e), s < 0 ? -pow(-s, e) : pow(s, e))
    }

    private static func v(_ x: Double, _ y: Double) -> V2 { V2(Float(x), Float(y)) }

    static func oval(_ cx: Double, _ cy: Double, _ a: Double, _ b: Double, _ n: Double, count: Int = 280) -> [V2] {
        (0..<count).map { i in
            let (x, y) = super2(2 * Double.pi * Double(i) / Double(count), n)
            return v(cx + a * x, cy + b * y)
        }
    }

    /// upright or lying bar with soft ends
    static func bar(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [V2] {
        let w = x1 - x0, h = y1 - y0
        if h < w {
            return bar(y0, x0, y1, x1).reversed().map { V2($0.y, $0.x) }
        }
        let a = w / 2, end = min(h / 2, a * 1.12), count = 110
        var out: [V2] = []
        for i in 0..<count {
            let (x, y) = super2(Double.pi * Double(i) / Double(count - 1), 2.25)
            out.append(v(x0 + a + a * x, y0 + end - end * abs(y)))
        }
        for i in 0..<count {
            let (x, y) = super2(Double.pi * Double(i) / Double(count - 1), 2.25)
            out.append(v(x0 + a - a * x, y1 - end + end * abs(y)))
        }
        return out
    }

    /// flat on the left, round on the right
    static func half(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, n: Double = 2.3, flat: Double = 0.12) -> [V2] {
        let rc = 4.5, b = (y1 - y0) / 2, cy = (y0 + y1) / 2
        let xs = x0 + rc + flat * (x1 - x0), a = x1 - xs
        var out: [V2] = []
        for i in 0..<160 {
            let (x, y) = super2(-Double.pi / 2 + Double.pi * Double(i) / 159, n)
            out.append(v(xs + a * abs(x), cy + b * y))
        }
        for i in 0..<24 {
            let k = Double.pi / 2 * Double(i) / 23
            out.append(v(x0 + rc - rc * sin(k), y1 - rc + rc * cos(k)))
        }
        for i in 0..<24 {
            let k = Double.pi / 2 * Double(i) / 23
            out.append(v(x0 + rc - rc * cos(k), y0 + rc - rc * sin(k)))
        }
        return out
    }

    static func mirrored(_ p: [V2], about c: Float) -> [V2] {
        p.reversed().map { V2(2 * c - $0.x, $0.y) }
    }

    /// smooth curve through a few points (centripetal Catmull-Rom)
    static func smooth(_ pts: [(Double, Double)], closed: Bool, steps: Int) -> [V2] {
        let p = pts.map { SIMD2<Double>($0.0, $0.1) }
        let n = p.count
        func at(_ i: Int) -> SIMD2<Double> {
            if closed { return p[((i % n) + n) % n] }
            if i < 0 { return p[0] * 2 - p[1] }
            if i >= n { return p[n - 1] * 2 - p[n - 2] }
            return p[i]
        }
        func knot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let d = b - a
            return max((d.x * d.x + d.y * d.y).squareRoot(), 1e-6).squareRoot()
        }
        var out: [V2] = []
        let last = closed ? n : n - 1
        for i in 0..<last {
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            let t0 = 0.0, t1 = t0 + knot(a, b), t2 = t1 + knot(b, c), t3 = t2 + knot(c, d)
            for k in 0..<steps {
                let u = t1 + (t2 - t1) * Double(k) / Double(steps)
                let a1 = (a * (t1 - u) + b * (u - t0)) / (t1 - t0)
                let a2 = (b * (t2 - u) + c * (u - t1)) / (t2 - t1)
                let a3 = (c * (t3 - u) + d * (u - t2)) / (t3 - t2)
                let b1 = (a1 * (t2 - u) + a2 * (u - t0)) / (t2 - t0)
                let b2 = (a2 * (t3 - u) + a3 * (u - t1)) / (t3 - t1)
                let q = (b1 * (t2 - u) + b2 * (u - t1)) / (t2 - t1)
                out.append(v(q.x, q.y))
            }
        }
        if !closed { out.append(v(p[n - 1].x, p[n - 1].y)) }
        return out
    }

    private struct Outline {
        var points: [(Double, Double)] = []
        mutating func add(_ x: Double, _ y: Double) { points.append((x, y)) }

        /// the wavy right side of a 3 or 8: two round lobes with a soft waist
        mutating func lobes(_ x0: Double, _ w1: Double, _ w2: Double, neck: Double, waist ny: Double) {
            let h = FlowGlyphs.height, q = h - ny
            add(x0 + 9, 0)
            add(x0 + w1 * 0.62, 0.95)
            add(x0 + w1 * 0.87, ny * 0.17)
            add(x0 + w1 * 0.985, ny * 0.36)
            add(x0 + w1 * 0.985, ny * 0.60)
            add(x0 + w1 * 0.87, ny * 0.82)
            add(x0 + neck, ny)
            add(x0 + w2 * 0.90, h - q * 0.80)
            add(x0 + w2 * 0.99, h - q * 0.58)
            add(x0 + w2 * 0.985, h - q * 0.35)
            add(x0 + w2 * 0.86, h - q * 0.16)
            add(x0 + w2 * 0.60, h - 0.95)
            add(x0 + 9, h)
        }
    }

    private static func three() -> [V2] {
        let h = height, x0 = 28.2
        var o = Outline()
        o.lobes(x0, 35.2, 37.8, neck: 28.6, waist: 36.4)
        o.add(x0 + 4.5, h)
        o.add(x0 + 1.3, h - 1.3)
        o.add(x0, h - 4.5)
        o.add(x0 - 0.1, h - 16)
        o.add(x0 - 1.6, h - 22.5)
        o.add(x0 - 6.6, h - 29.2)
        o.add(x0 - 9.6, 37.8)
        o.add(x0 - 6.8, 31)
        o.add(x0 - 1.7, 24.6)
        o.add(x0 - 0.1, 18)
        o.add(x0, 4.5)
        o.add(x0 + 1.3, 1.3)
        o.add(x0 + 4.5, 0)
        return smooth(o.points, closed: true, steps: 12)
    }

    private static func halfEight() -> [V2] {
        let h = height, x0 = 35.0
        var o = Outline()
        o.lobes(x0, 28.8, 30.9, neck: 22, waist: 36.4)
        o.add(x0 + 4.5, h)
        o.add(x0 + 1.3, h - 1.3)
        o.add(x0, h - 4.5)
        o.add(x0, h * 0.66)
        o.add(x0, h * 0.33)
        o.add(x0, 4.5)
        o.add(x0 + 1.3, 1.3)
        o.add(x0 + 4.5, 0)
        return smooth(o.points, closed: true, steps: 12)
    }

    private static func turned(_ pieces: [FlowPiece], width: Float) -> [FlowPiece] {
        let c = V2(width, Float(height))
        return pieces.map { piece in
            switch piece {
            case let .dot(p, r): return .dot(c - p, r)
            case let .outline(p): return .outline(p.map { c - $0 })
            case let .strokes(s): return .strokes(s.map { FlowStroke(line: $0.line.map { c - $0 }, radius: $0.radius, closed: $0.closed) })
            }
        }
    }

    private static func dot(_ x: Double, _ y: Double) -> FlowPiece { .dot(v(x, y), 12.85) }
    private static func capsule(_ a: (Double, Double), _ b: (Double, Double), _ r: Float) -> FlowPiece {
        .strokes([FlowStroke(line: [v(a.0, a.1), v(b.0, b.1)], radius: r, closed: false)])
    }

    // MARK: style I

    private static func makeOne(_ digit: Int) -> FlowGlyph {
        let h = height
        let pieces: [FlowPiece]
        switch digit {
        case 0: pieces = [.outline(oval(32.95, 38.15, 32.95, 38.75, 2.3))]
        case 1: pieces = [dot(12.85, 26.85), .outline(bar(28.6, 0, 55.8, h))]
        case 2: pieces = [dot(12.85, 18.05), .outline(half(28.6, 0, 63.6, 47.3)), .outline(bar(3.6, 50.6, 66.5, h))]
        case 3: pieces = [.outline(three()), dot(12.85, h - 12.85), dot(12.85, 12.85)]
        case 4: pieces = [capsule((12.95, 48.1), (33.75, 12.95), 12.95), .outline(bar(34.4, 34.5, 61.6, h))]
        case 5: pieces = [.outline(half(29.5, 29.9, 64.1, h)), dot(13.45, h - 12.85), .outline(bar(0, 0, 27.2, 47.3)), .outline(bar(30.1, 0, 62.8, 25.7))]
        case 6: pieces = six()
        case 7: pieces = [.outline(bar(0, 0, 33.1, 25.7)), capsule((28, 63.2), (53.4, 13.1), 13.1)]
        case 8: pieces = [.outline(halfEight()), .outline(mirrored(halfEight(), about: 32.95))]
        default: pieces = turned(six(), width: 65.9)
        }
        let width: [Float] = [65.9, 55.8, 66.5, 66.0, 61.6, 64.1, 65.9, 66.5, 65.9, 65.9]
        let left: [Float] = [2.3, 2.1, 2.1, 2.1, 1.9, 2.1, 2.2, 2.1, 2.3, 2.3]
        let advance: [Float] = [70.4, 61.5, 70.4, 70.4, 67.3, 70.4, 70.4, 70.4, 70.4, 70.4]
        return FlowGlyph(pieces: pieces, width: width[digit], left: left[digit], advance: advance[digit], top: -1.5)
    }

    private static func six() -> [FlowPiece] {
        [.outline(mirrored(half(0, 0, 32.4, height, n: 2.2, flat: 0.02), about: 16.2)), .outline(half(36.4, 30, 66, height)), dot(48.35, 12.95)]
    }

    // MARK: style II

    private static func pen(_ p: [(Double, Double)], _ r: Float) -> FlowStroke {
        FlowStroke(line: smooth(p, closed: false, steps: 14), radius: r, closed: false)
    }
    private static func straight(_ a: (Double, Double), _ b: (Double, Double), _ r: Float) -> FlowStroke {
        FlowStroke(line: [v(a.0, a.1), v(b.0, b.1)], radius: r, closed: false)
    }
    private static func ring(_ cx: Double, _ cy: Double, _ a: Double, _ b: Double, _ r: Float) -> FlowStroke {
        FlowStroke(line: oval(cx, cy, a, b, 2.35, count: 180), radius: r, closed: true)
    }

    private static func makeTwo(_ digit: Int) -> FlowGlyph {
        let sixStrokes: [FlowStroke] = [pen([(51.2, 10.4), (42, 8.5), (31, 8.6), (19.4, 13.8), (11.4, 25), (8.7, 40), (11.2, 52)], 8.3),
                                        ring(33, 51.1, 21.3, 16.9, 8.4)]
        let s: [FlowStroke]
        switch digit {
        case 0: s = [ring(32.4, 38.15, 23.9, 30, 8.4)]
        case 1: s = [straight((8.1, 18.8), (31.6, 8.9), 7.9), straight((32.4, 8.4), (32.4, 66), 8.4)]
        case 2: s = [pen([(8.2, 17.4), (14.5, 11.5), (24, 8.4), (35, 8.6), (45, 13), (48.9, 23), (45.2, 32.3), (36.2, 41.6), (23.6, 50.6), (11.6, 60), (9.3, 65.2)], 8.3),
                     straight((9.6, 66.3), (52.1, 66.3), 8.4)]
        case 3: s = [pen([(7.8, 15.6), (15, 11.2), (27, 8.4), (38, 9.2), (47, 14), (49.6, 22.5), (45.8, 31.5), (35, 36.8), (28, 37.4)], 8.2),
                     pen([(28, 37.4), (37, 38.2), (47.5, 43.5), (52, 53), (48, 62.3), (38, 67.2), (27, 67.9), (15, 65.2), (7.8, 60.6)], 8.2)]
        case 4: s = [straight((32.4, 8.2), (12.6, 39.1), 8.35), pen([(17.7, 31.1), (12.6, 39.1), (9.4, 44.6), (9, 49.3), (11.6, 52.4), (16.5, 53), (24, 53)], 8.35),
                     straight((16.5, 53), (52.4, 53), 8.35), straight((52.4, 34.8), (52.4, 67.3), 8.5)]
        case 5: s = [straight((50.6, 8.3), (9.6, 8.3), 8.3), straight((9.6, 8.9), (9.1, 24), 8.5),
                     pen([(9.4, 16), (9.1, 24), (9.2, 30.4), (11.2, 34.6), (15.6, 36.2), (23, 36.2), (34, 36.3), (45.5, 40.5), (50.6, 51), (46.5, 61), (36, 65.9), (25, 66.3), (14, 64.2), (7.8, 61.8)], 8.35)]
        case 6: s = sixStrokes
        case 7: s = [straight((8.2, 8.3), (50.6, 8.3), 8.3), straight((50.2, 9.4), (23.2, 66.3), 8.3)]
        case 8: s = [ring(31.9, 22.9, 20.6, 14.5, 8.5), ring(31.9, 52.3, 22.7, 15.6, 8.5)]
        default: s = sixStrokes
        }
        let base: [FlowPiece] = [.strokes(s)]
        let width: [Float] = [64.8, 40.8, 60.5, 60.6, 60.9, 59.3, 62.8, 59.4, 63.8, 62.8]
        let left: [Float] = [2.8, 1.8, 5.6, 6.0, 4.5, 6.1, 3.8, 7.2, 3.3, 3.8]
        let advance: [Float] = [70.4, 47.7, 70.4, 70.4, 70.4, 70.4, 70.4, 70.4, 70.4, 70.4]
        let top: [Float] = [-1.5, -0.5, -1.5, -1.5, -1.0, 0, -1.5, 0, -1.5, -1.5]
        return FlowGlyph(pieces: digit == 9 ? turned(base, width: 62.8) : base, width: width[digit], left: left[digit], advance: advance[digit], top: top[digit])
    }
}

/// Where the digits sit on the 40 mm screen.
enum FlowLayout {
    static let screen = V2(162, 197)
    static let rowCentres: (Float, Float) = (55.5, 141.5)
    static let right: Float = 150.5
    static let tracking: Float = 3

    /// on the full hour only the hour shows, as one large number
    static func pieces(hour: Int, minute: Int, style: FlowStyle) -> [FlowPiece] {
        if minute == 0 { return large(hour, style) }
        return row(hour, centre: rowCentres.0, style) + row(minute, centre: rowCentres.1, style)
    }

    private static func row(_ value: Int, centre: Float, _ style: FlowStyle) -> [FlowPiece] {
        let a = FlowGlyphs.glyph(value / 10, style), b = FlowGlyphs.glyph(value % 10, style)
        let xb = right - b.width
        let xa = xb - b.left - tracking - (a.advance - a.left)
        let y = centre - FlowGlyphs.capHeight / 2
        let unit = V2(1, 1)
        return a.pieces.map { $0.placed(scale: unit, at: V2(xa, y + a.top)) } + b.pieces.map { $0.placed(scale: unit, at: V2(xb, y + b.top)) }
    }

    private static func large(_ hour: Int, _ style: FlowStyle) -> [FlowPiece] {
        let middle = screen.y / 2
        if hour < 10 {
            let size: Float = hour < 4 ? 172.5 : 177
            let k = size / FlowGlyphs.size
            let g = FlowGlyphs.glyph(hour, style)
            var x = screen.x / 2 - g.width * k / 2
            if hour == 1 { x += style == .one ? -7.5 : -6 }
            if hour == 5 { x += style == .one ? 4.25 : 0.75 }
            let y = middle - FlowGlyphs.capHeight * k / 2 + g.top * k
            return g.pieces.map { $0.placed(scale: V2(k, k), at: V2(x, y)) }
        }
        let small = hour == 20 || hour >= 22
        let size: Float = small ? (style == .one ? 125 : 129.5) : 157.5
        let k = size / FlowGlyphs.size
        let b = FlowGlyphs.glyph(hour % 10, style)
        let bar = style == .one && hour < 20
        let total: Float = hour == 11 ? (style == .one ? 92 : 109) : (small ? (style == .one ? 144 : 137) : (style == .one ? 133 : 136))
        let gap: Float = small ? 5 : 8
        let top = middle - FlowGlyphs.capHeight * k / 2
        let x0 = screen.x / 2 - total / 2
        // a leading 1 of style I is a plain bar
        let simpleOne: [FlowPiece] = [.outline(FlowGlyphs.bar(0, 0, 27.2 * 0.86, FlowGlyphs.height))]
        if hour == 11 && style == .one {
            let w = (total - gap) / 2, s = V2(w / (27.2 * 0.86), k)
            return simpleOne.map { $0.placed(scale: s, at: V2(x0, top - 1.5 * k)) } + simpleOne.map { $0.placed(scale: s, at: V2(x0 + w + gap, top - 1.5 * k)) }
        }
        let a = FlowGlyphs.glyph(hour / 10, style)
        let aPieces = bar ? simpleOne : a.pieces
        let aWidth: Float = bar ? 27.2 * 0.86 : a.width
        // both digits get the same squeeze so that the number fills its width
        let squeeze: Float = bar ? 1 : min(1, (total - gap) / ((aWidth + b.width) * k))
        let wa = aWidth * k * squeeze
        let sb = V2((total - gap - wa) / b.width, k)
        return aPieces.map { $0.placed(scale: V2(k * squeeze, k), at: V2(x0, top + a.top * k)) }
            + b.pieces.map { $0.placed(scale: sb, at: V2(x0 + wa + gap, top + b.top * k)) }
    }
}
