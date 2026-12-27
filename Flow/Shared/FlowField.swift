import Foundation

/// For every pixel: how far it is from the edge of the glass (points, negative inside) and which way that edge faces.
/// The distance comes from the curves themselves, the direction from how the distance changes to the next pixels.
final class FlowField: @unchecked Sendable {
    static let width = 324, height = 394
    static let far: Float = 99
    /// So far around a digit without exact outlines the distance is known, points. The small time throws a shadow on the glass
    /// that needs 14, the digits themselves only 1.
    private static let reach: Float = 16

    let d: UnsafeMutablePointer<Float>
    let nx: UnsafeMutablePointer<Float>
    let ny: UnsafeMutablePointer<Float>
    let style: FlowStyle
    /// one large number instead of two rows
    let single: Bool
    /// the right and the upper end of the digits, in pixels: from there the light mode makes them small
    private(set) var corner = V2(Float(width), 0)

    init(hour: Int, minute: Int, style: FlowStyle, outlines: FlowOutlines? = FlowOutlines.shared) {
        let n = Self.width * Self.height
        d = .allocate(capacity: n)
        nx = .allocate(capacity: n)
        ny = .allocate(capacity: n)
        d.initialize(repeating: Self.far, count: n)
        nx.initialize(repeating: 0, count: n)
        ny.initialize(repeating: 0, count: n)
        self.style = style
        single = minute == 0
        if let outlines {
            FlowDistance.measure(outlines.contours(hour: hour, minute: minute, style: style), into: d, width: Self.width, height: Self.height)
        } else {
            for piece in FlowLayout.pieces(hour: hour, minute: minute, style: style) { add(piece) }
        }
        face()
        var right = -1, top = Self.height
        for y in 0..<Self.height {
            let row = d + y * Self.width
            guard let last = (0..<Self.width).last(where: { row[$0] < 0 }) else { continue }
            right = max(right, last)
            top = min(top, y)
        }
        if right >= 0 { corner = V2(Float(right + 1), Float(top)) }
    }

    deinit {
        d.deallocate()
        nx.deallocate()
        ny.deallocate()
    }

    private struct Hit { var d: Float; var n: V2 }

    private func fill(from lo: V2, to hi: V2, _ measure: (V2) -> Hit) {
        let r = Self.reach
        let x0 = max(0, Int((lo.x - r) * 2)), x1 = min(Self.width - 1, Int((hi.x + r) * 2))
        let y0 = max(0, Int((lo.y - r) * 2)), y1 = min(Self.height - 1, Int((hi.y + r) * 2))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let hit = measure(V2((Float(x) + 0.5) / 2, (Float(y) + 0.5) / 2))
                let i = y * Self.width + x
                if hit.d < d[i] {
                    d[i] = hit.d
                    nx[i] = hit.n.x
                    ny[i] = hit.n.y
                }
            }
        }
    }

    private func add(_ piece: FlowPiece) {
        switch piece {
        case let .dot(c, r):
            fill(from: c - r, to: c + r) { p in
                let q = p - c, l = max(length(q), 1e-5)
                return Hit(d: l - r, n: q / l)
            }
        case let .outline(points):
            let path = FlowPath(points, closed: true)
            fill(from: path.lo, to: path.hi) { p in
                let h = path.nearest(p)
                let n = h.side
                let away = p - h.point
                let outside = (away.x * n.x + away.y * n.y) * path.outward >= 0
                return Hit(d: outside ? h.distance : -h.distance, n: n * path.outward)
            }
        case let .strokes(strokes):
            let paths = strokes.map { FlowPath($0.line, closed: $0.closed) }
            var lo = V2(repeating: Self.far * 9), hi = V2(repeating: -Self.far * 9)
            for (s, p) in zip(strokes, paths) {
                lo = V2(min(lo.x, p.lo.x - s.radius), min(lo.y, p.lo.y - s.radius))
                hi = V2(max(hi.x, p.hi.x + s.radius), max(hi.y, p.hi.y + s.radius))
            }
            let radii = strokes.map(\.radius)
            melt(from: lo, to: hi) { p in
                var out = Hit(d: Self.far, n: V2(0, 0))
                for k in 0..<paths.count {
                    let h = paths[k].nearest(p)
                    let away = p - h.point
                    var n = h.side
                    if h.atEnd {
                        n = away / max(h.distance, 1e-5)
                    } else if away.x * n.x + away.y * n.y < 0 {
                        n = -n
                    }
                    let e = h.distance - radii[k]
                    if k == 0 {
                        out = Hit(d: e, n: n)
                        continue
                    }
                    // strokes melt together over 2 pt; where one simply continues the other nothing swells
                    let m = max(0, min(1, 0.5 + 0.5 * (e - out.d) / 2))
                    let bend = min(1, max(0, 1 - (n.x * out.n.x + n.y * out.n.y)))
                    let mixed = n * (1 - m) + out.n * m
                    out = Hit(d: e * (1 - m) + out.d * m - 2 * m * (1 - m) * bend, n: mixed / max(length(mixed), 1e-5))
                }
                return out
            }
        }
    }

    /// Strokes that cross are one piece of glass: find the common outline first, then measure from that outline.
    private func melt(from lo: V2, to hi: V2, _ measure: (V2) -> Hit) {
        let r = Self.reach
        let x0 = max(0, Int((lo.x - r) * 2)), x1 = min(Self.width - 1, Int((hi.x + r) * 2))
        let y0 = max(0, Int((lo.y - r) * 2)), y1 = min(Self.height - 1, Int((hi.y + r) * 2))
        guard x0 < x1, y0 < y1 else { return }
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        func place(_ x: Int, _ y: Int) -> V2 { V2((Float(x0 + x) + 0.5) / 2, (Float(y0 + y) + 0.5) / 2) }
        var rough = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w { rough[y * w + x] = measure(place(x, y)).d }
        }

        /// where the outline crosses the line between two neighbouring pixels
        func crossing(_ p: V2, _ dp: Float, _ q: V2, _ dq: Float) -> (V2, V2) {
            var a = p, da = dp, b = q, db = dq
            var at = p, hit = Hit(d: dp, n: V2(0, 0))
            for _ in 0..<4 {
                let t = min(0.98, max(0.02, da / (da - db)))
                at = a + (b - a) * t
                hit = measure(at)
                if abs(hit.d) < 0.002 { break }
                if (hit.d < 0) == (da < 0) { a = at; da = hit.d } else { b = at; db = hit.d }
            }
            return (at, hit.n)
        }
        // each crossing belongs to two cells: both must use the very same point
        var across: [Int: (V2, V2)] = [:]
        func edge(_ i: Int, _ j: Int) -> (V2, V2) {
            let key = i * 2 + (j == i + 1 ? 0 : 1)
            if let known = across[key] { return known }
            let found = crossing(place(i % w, i / w), rough[i], place(j % w, j / w), rough[j])
            across[key] = found
            return found
        }
        var from: [(V2, V2)] = [], to: [(V2, V2)] = []
        for y in 0..<(h - 1) {
            for x in 0..<(w - 1) {
                let i = y * w + x
                let inside = [rough[i] < 0, rough[i + 1] < 0, rough[i + w + 1] < 0, rough[i + w] < 0]
                var ends: [(V2, V2)] = []
                if inside[0] != inside[1] { ends.append(edge(i, i + 1)) }
                if inside[1] != inside[2] { ends.append(edge(i + 1, i + 1 + w)) }
                if inside[2] != inside[3] { ends.append(edge(i + w, i + w + 1)) }
                if inside[3] != inside[0] { ends.append(edge(i, i + w)) }
                var k = 0
                while k + 1 < ends.count {
                    from.append(ends[k])
                    to.append(ends[k + 1])
                    k += 2
                }
            }
        }
        guard !from.isEmpty else { return }
        let outline = FlowPath(from: from, to: to)
        for y in 0..<h {
            for x in 0..<w where rough[y * w + x] < r {
                let hit = outline.nearest(place(x, y))
                let e = rough[y * w + x] < 0 ? -hit.distance : hit.distance
                let i = (y0 + y) * Self.width + x0 + x
                if e < d[i] {
                    d[i] = e
                    nx[i] = hit.side.x
                    ny[i] = hit.side.y
                }
            }
        }
    }

    /// which way the edge faces: the difference of the distance between the neighbours on both sides
    private func face() {
        let w = Self.width, h = Self.height
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if d[i] > 2 {
                    nx[i] = 0
                    ny[i] = 0
                    continue
                }
                let a = d[y * w + min(w - 1, x + 1)] - d[y * w + max(0, x - 1)]
                let b = d[min(h - 1, y + 1) * w + x] - d[max(0, y - 1) * w + x]
                let l = max((a * a + b * b).squareRoot(), 1e-9)
                nx[i] = a / l
                ny[i] = b / l
            }
        }
    }
}

@inline(__always) func length(_ a: V2) -> Float { (a.x * a.x + a.y * a.y).squareRoot() }

/// A fine polyline that answers "what is the nearest point, and which way does the curve face there?"
private struct FlowPath {
    struct Hit { var distance: Float; var point: V2; var side: V2; var atEnd: Bool }

    let a: [V2], ab: [V2], inverse: [Float], sideA: [V2], sideB: [V2]
    let closed: Bool
    let lo: V2, hi: V2
    /// +1 or -1: turns `side` to the outside of a closed outline
    let outward: Float

    init(_ raw: [V2], closed: Bool) {
        var p: [V2] = []
        for q in raw where p.isEmpty || length(q - p[p.count - 1]) > 1e-3 { p.append(q) }
        if closed, p.count > 2, length(p[0] - p[p.count - 1]) <= 1e-3 { p.removeLast() }
        let n = p.count, segments = closed ? n : n - 1
        var tangent: [V2] = []
        for i in 0..<n {
            let before = closed ? p[(i + n - 1) % n] : p[max(0, i - 1)]
            let after = closed ? p[(i + 1) % n] : p[min(n - 1, i + 1)]
            // each neighbour counts by how close it is, so uneven spacing does not bend the direction
            let u = p[i] - before, w = after - p[i]
            let lu = length(u), lw = length(w)
            var t = V2(0, 0)
            if lu > 0 { t += u / lu * (lw + 1e-4) }
            if lw > 0 { t += w / lw * (lu + 1e-4) }
            tangent.append(t / max(length(t), 1e-6))
        }
        var a: [V2] = [], ab: [V2] = [], inverse: [Float] = [], sideA: [V2] = [], sideB: [V2] = []
        var area: Float = 0
        for i in 0..<segments {
            let q = p[i], r = p[(i + 1) % n], s = r - q
            a.append(q)
            ab.append(s)
            inverse.append(1 / max(s.x * s.x + s.y * s.y, 1e-9))
            let ta = tangent[i], tb = tangent[(i + 1) % n]
            sideA.append(V2(ta.y, -ta.x))
            sideB.append(V2(tb.y, -tb.x))
            area += q.x * r.y - r.x * q.y
        }
        self.a = a
        self.ab = ab
        self.inverse = inverse
        self.sideA = sideA
        self.sideB = sideB
        self.closed = closed
        outward = area >= 0 ? 1 : -1
        var lo = p[0], hi = p[0]
        for q in p {
            lo = V2(min(lo.x, q.x), min(lo.y, q.y))
            hi = V2(max(hi.x, q.x), max(hi.y, q.y))
        }
        self.lo = lo
        self.hi = hi
    }

    /// loose pieces of an outline; every end has its point and the direction to the outside
    init(from: [(V2, V2)], to: [(V2, V2)]) {
        a = from.map { $0.0 }
        ab = zip(from, to).map { $1.0 - $0.0 }
        inverse = zip(from, to).map { pair -> Float in
            let s = pair.1.0 - pair.0.0
            return 1 / max(s.x * s.x + s.y * s.y, 1e-9)
        }
        sideA = from.map { $0.1 }
        sideB = to.map { $0.1 }
        closed = true
        outward = 1
        lo = V2(0, 0)
        hi = V2(0, 0)
    }

    @inline(__always) func nearest(_ p: V2) -> Hit {
        var best: Float = 0, along: Float = 0
        let n = a.count
        let index = a.withUnsafeBytes { a in
            ab.withUnsafeBytes { ab in
                Int(flow_nearest(a.bindMemory(to: Float.self).baseAddress!, ab.bindMemory(to: Float.self).baseAddress!, inverse, Int32(n),
                                 p.x, p.y, &along, &best))
            }
        }
        let side = sideA[index] * (1 - along) + sideB[index] * along
        let atEnd = !closed && ((index == 0 && along <= 0) || (index == n - 1 && along >= 1))
        return Hit(distance: best.squareRoot(), point: a[index] + ab[index] * along, side: side / max(length(side), 1e-6), atEnd: atEnd)
    }
}
