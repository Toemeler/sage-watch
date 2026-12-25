import Foundation

/// Exact outlines of the digits from a private file in the app ("digits.json"). The file is not part of this
/// repository. Without it the app draws its own digits (FlowShapes).
final class FlowOutlines: Sendable {
    struct Place: Decodable, Sendable {
        /// name of the outline, its size, and where it starts (points)
        var g: String
        var s: Float?
        var x: Float
        var y: Float?
    }

    private struct File: Decodable {
        var size: Float
        /// height of the writing line of the upper and lower row
        var base: [Float]
        /// closed curves out of lines (2 points) and curves (3 or 4 points), for size 1
        var glyphs: [String: [[[[Float]]]]]
        /// per style ("1", "2"): the digits of 0...59
        var rows: [String: [[Place]]]
        /// per style: the large number of a full hour, 0...23
        var hours: [String: [Place]]
    }

    static let shared: FlowOutlines? = Bundle.main.url(forResource: "digits", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap(FlowOutlines.init)

    private let file: File

    init?(_ data: Data) {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.base.count == 2 else { return nil }
        for style in ["1", "2"] {
            guard let rows = file.rows[style], rows.count == 60, let hours = file.hours[style], hours.count == 24 else { return nil }
            for place in rows.joined() where file.glyphs[place.g] == nil { return nil }
            for place in hours where file.glyphs[place.g] == nil || place.s == nil || place.y == nil { return nil }
        }
        for curve in file.glyphs.values.joined().joined() where !(2...4).contains(curve.count) || curve.contains(where: { $0.count != 2 }) { return nil }
        self.file = file
    }

    /// closed outlines in pixels, in steps of about half a pixel
    func contours(hour: Int, minute: Int, style: FlowStyle) -> [[V2]] {
        let key = style == .one ? "1" : "2"
        guard let rows = file.rows[key], let hours = file.hours[key] else { return [] }
        var out: [[V2]] = []
        if minute == 0 {
            let place = hours[hour % 24]
            add(place.g, size: place.s ?? file.size, at: V2(place.x, place.y ?? 0), to: &out)
            return out
        }
        for (value, base) in [(hour, file.base[0]), (minute, file.base[1])] {
            for place in rows[value % 60] { add(place.g, size: file.size, at: V2(place.x, base), to: &out) }
        }
        return out
    }

    private func add(_ name: String, size: Float, at origin: V2, to out: inout [[V2]]) {
        for contour in file.glyphs[name] ?? [] {
            var points: [V2] = []
            for curve in contour {
                let p = curve.map { q -> V2 in
                    let place = V2(q[0], q[1]) * size + origin
                    return place * 2
                }
                var way: Float = 0
                for i in 1..<p.count { way += length(p[i] - p[i - 1]) }
                let steps = p.count == 2 ? 1 : max(2, Int((way / 0.5).rounded(.up)))
                for i in 0..<steps {
                    let t = Float(i) / Float(steps), u = 1 - t
                    switch p.count {
                    case 2:
                        points.append(p[0])
                    case 3:
                        let a: V2 = p[0] * (u * u) + p[1] * (2 * u * t)
                        points.append(a + p[2] * (t * t))
                    default:
                        let a: V2 = p[0] * (u * u * u) + p[1] * (3 * u * u * t)
                        let b: V2 = p[2] * (3 * u * t * t) + p[3] * (t * t * t)
                        points.append(a + b)
                    }
                }
            }
            out.append(points)
        }
    }
}

/// Distance of every pixel to a set of closed outlines, exact to the curve itself.
enum FlowDistance {
    /// pieces of outline, at most four pixels long
    private typealias Piece = SIMD4<Float>

    /// square of the distance from a point to a piece
    @inline(__always) private static func square(_ s: Piece, _ x: Float, _ y: Float) -> Float {
        let dx = s.z - s.x, dy = s.w - s.y
        let l = dx * dx + dy * dy
        let t = l > 0 ? min(1, max(0, ((x - s.x) * dx + (y - s.y) * dy) / l)) : 0
        let ex = x - s.x - t * dx, ey = y - s.y - t * dy
        return ex * ex + ey * ey
    }

    /// writes the distance in points (negative inside) for each of the w x h pixels
    static func measure(_ contours: [[V2]], into d: UnsafeMutablePointer<Float>, width w: Int, height h: Int) {
        let n = w * h
        let best = UnsafeMutablePointer<Float>.allocate(capacity: n), id = UnsafeMutablePointer<Int32>.allocate(capacity: n)
        best.initialize(repeating: 1e9, count: n)
        id.initialize(repeating: -1, count: n)
        defer {
            best.deallocate()
            id.deallocate()
        }
        var pieces: [Piece] = []
        var crossings = [[Float]](repeating: [], count: h)
        for c in contours {
            for i in c.indices {
                let a = c[i], b = c[i + 1 == c.count ? 0 : i + 1]
                let parts = max(1, Int((length(b - a) / 4).rounded(.up)))
                for q in 0..<parts {
                    let p0 = a + (b - a) * (Float(q) / Float(parts)), p1 = a + (b - a) * (Float(q + 1) / Float(parts))
                    let s = Piece(p0.x, p0.y, p1.x, p1.y), k = Int32(pieces.count)
                    pieces.append(s)
                    // the pixels right beside the outline know their piece at once
                    let x0 = max(0, Int((min(p0.x, p1.x) - 2).rounded(.down))), x1 = min(w - 1, Int((max(p0.x, p1.x) + 1).rounded(.up)))
                    let y0 = max(0, Int((min(p0.y, p1.y) - 2).rounded(.down))), y1 = min(h - 1, Int((max(p0.y, p1.y) + 1).rounded(.up)))
                    guard x0 <= x1, y0 <= y1 else { continue }
                    for y in y0...y1 {
                        for x in x0...x1 {
                            let v = square(s, Float(x) + 0.5, Float(y) + 0.5), i = y * w + x
                            if v < best[i] {
                                best[i] = v
                                id[i] = k
                            }
                        }
                    }
                }
                // where this side crosses the middle of a row of pixels
                if a.y != b.y {
                    let lo = min(a.y, b.y), hi = max(a.y, b.y)
                    var y = max(0, Int((lo - 0.5).rounded(.up)))
                    while y < h, Float(y) + 0.5 < hi {
                        crossings[y].append(a.x + (b.x - a.x) * (Float(y) + 0.5 - a.y) / (b.y - a.y))
                        y += 1
                    }
                }
            }
        }
        // everyone else asks the neighbours whose piece is the nearest, in both directions, twice
        pieces.withUnsafeBufferPointer { pieces in
            @inline(__always) func ask(_ i: Int, _ j: Int, _ x: Int, _ y: Int) {
                let k = id[j]
                if k < 0 || k == id[i] { return }
                let v = square(pieces[Int(k)], Float(x) + 0.5, Float(y) + 0.5)
                if v < best[i] {
                    best[i] = v
                    id[i] = k
                }
            }
            for _ in 0..<2 {
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        if x > 0 { ask(i, i - 1, x, y) }
                        if y > 0 {
                            ask(i, i - w, x, y)
                            if x > 0 { ask(i, i - w - 1, x, y) }
                            if x < w - 1 { ask(i, i - w + 1, x, y) }
                        }
                    }
                    for x in stride(from: w - 2, through: 0, by: -1) { ask(y * w + x, y * w + x + 1, x, y) }
                }
                for y in stride(from: h - 1, through: 0, by: -1) {
                    for x in stride(from: w - 1, through: 0, by: -1) {
                        let i = y * w + x
                        if x < w - 1 { ask(i, i + 1, x, y) }
                        if y < h - 1 {
                            ask(i, i + w, x, y)
                            if x > 0 { ask(i, i + w - 1, x, y) }
                            if x < w - 1 { ask(i, i + w + 1, x, y) }
                        }
                    }
                    for x in 1..<w { ask(y * w + x, y * w + x - 1, x, y) }
                }
            }
        }
        for y in 0..<h {
            let row = crossings[y].sorted()
            var k = 0, inside = false
            for x in 0..<w {
                while k < row.count, row[k] <= Float(x) + 0.5 {
                    inside.toggle()
                    k += 1
                }
                let v = best[y * w + x].squareRoot() / 2
                d[y * w + x] = inside ? -v : v
            }
        }
    }
}
