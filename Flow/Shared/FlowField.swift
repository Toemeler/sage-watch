import Foundation

/// For every pixel: how far it is from the edge of the glass (points, negative inside) and which way that edge faces.
/// Both come from the curves themselves. Edge directions are blended along the curve, because the lens
/// magnifies the smallest jump into a visible crack.
final class FlowField: @unchecked Sendable {
    static let width = 324, height = 394
    static let far: Float = 99

    let d: UnsafeMutablePointer<Float>
    let nx: UnsafeMutablePointer<Float>
    let ny: UnsafeMutablePointer<Float>
    let style: FlowStyle
    /// one large number instead of two rows
    let single: Bool

    init(hour: Int, minute: Int, style: FlowStyle) {
        let n = Self.width * Self.height
        d = .allocate(capacity: n)
        nx = .allocate(capacity: n)
        ny = .allocate(capacity: n)
        d.initialize(repeating: Self.far, count: n)
        nx.initialize(repeating: 0, count: n)
        ny.initialize(repeating: 0, count: n)
        self.style = style
        single = minute == 0
        for piece in FlowLayout.pieces(hour: hour, minute: minute, style: style) { add(piece) }
        soften()
    }

    deinit {
        d.deallocate()
        nx.deallocate()
        ny.deallocate()
    }

    private struct Hit { var d: Float; var n: V2 }

    private func fill(from lo: V2, to hi: V2, _ measure: (V2) -> Hit) {
        let x0 = max(0, Int((lo.x - 2) * 2)), x1 = min(Self.width - 1, Int((hi.x + 2) * 2))
        let y0 = max(0, Int((lo.y - 2) * 2)), y1 = min(Self.height - 1, Int((hi.y + 2) * 2))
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
        let x0 = max(0, Int((lo.x - 2) * 2)), x1 = min(Self.width - 1, Int((hi.x + 2) * 2))
        let y0 = max(0, Int((lo.y - 2) * 2)), y1 = min(Self.height - 1, Int((hi.y + 2) * 2))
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
            for x in 0..<w where rough[y * w + x] < 2.5 {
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

    /// Along the middle of a piece the direction flips from one side to the other. Averaging a few pixels lets
    /// the bending fade to nothing there instead of jumping.
    private func soften() {
        let w = Self.width, h = Self.height
        let weights: [Float] = [1, 4, 6, 4, 1]
        var ax = [Float](repeating: 0, count: w * h), ay = ax
        func pass(_ step: Int, _ sx: UnsafePointer<Float>, _ sy: UnsafePointer<Float>, _ tx: inout [Float], _ ty: inout [Float]) {
            for y in 2..<(h - 2) {
                for x in 2..<(w - 2) {
                    let i = y * w + x
                    if d[i] > 1.6 { continue }
                    var a: Float = 0, b: Float = 0, sum: Float = 0
                    for k in -2...2 {
                        let j = i + k * step
                        if d[j] > 1.6 { continue }
                        let weight = weights[k + 2]
                        a += sx[j] * weight
                        b += sy[j] * weight
                        sum += weight
                    }
                    tx[i] = a / sum
                    ty[i] = b / sum
                }
            }
        }
        pass(1, nx, ny, &ax, &ay)
        var bx = ax, by = ay
        ax.withUnsafeBufferPointer { px in
            ay.withUnsafeBufferPointer { py in
                pass(w, px.baseAddress!, py.baseAddress!, &bx, &by)
            }
        }
        for i in 0..<(w * h) where d[i] <= 1.6 {
            nx[i] = bx[i]
            ny[i] = by[i]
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
        var best = Float.greatestFiniteMagnitude, index = 0, along: Float = 0
        let n = a.count
        a.withUnsafeBufferPointer { a in
            ab.withUnsafeBufferPointer { ab in
                inverse.withUnsafeBufferPointer { inverse in
                    for i in 0..<n {
                        let q = p - a[i], s = ab[i]
                        let u = max(0, min(1, (q.x * s.x + q.y * s.y) * inverse[i]))
                        let ex = q.x - s.x * u, ey = q.y - s.y * u
                        let e = ex * ex + ey * ey
                        if e < best {
                            best = e
                            index = i
                            along = u
                        }
                    }
                }
            }
        }
        let side = sideA[index] * (1 - along) + sideB[index] * along
        let atEnd = !closed && ((index == 0 && along <= 0) || (index == n - 1 && along >= 1))
        return Hit(distance: best.squareRoot(), point: a[index] + ab[index] * along, side: side / max(length(side), 1e-6), atEnd: atEnd)
    }
}

/// What each glass pixel shows: where the lens looks, how much of the pixel is glass, how bright the rim is.
struct FlowGlass {
    struct Setup: Equatable {
        /// size of the upper and lower row (1 awake, 0.95 always-on)
        var rows = V2(1, 1)
        /// width of the bright rim in points
        var rim: Float = 1.5
        /// makes all pieces thinner (while the style changes)
        var thinner: Float = 0
    }

    /// the pixels, and where the samples of each one start
    private(set) var index: [Int32] = []
    private(set) var first: [Int32] = []
    /// per sample: position in the half-size picture, how much of the pixel it covers, how bright the rim is
    private(set) var x: [Float] = []
    private(set) var y: [Float] = []
    private(set) var cover: [Float] = []
    private(set) var rim: [Float] = []

    static let lensDepth: Float = 11
    /// cos 70 degrees
    static let spread: Float = 0.34202

    mutating func build(_ field: FlowField, _ setup: Setup) {
        index.removeAll(keepingCapacity: true)
        first.removeAll(keepingCapacity: true)
        x.removeAll(keepingCapacity: true)
        y.removeAll(keepingCapacity: true)
        cover.removeAll(keepingCapacity: true)
        rim.removeAll(keepingCapacity: true)
        let w = FlowField.width, h = FlowField.height
        let lens = field.style.lens
        let plain = setup.rows == V2(1, 1)
        for py in 0..<h {
            let upper = field.single || Float(py) < Float(h) / 2
            let s = upper ? setup.rows.x : setup.rows.y
            let cy = field.single ? Float(h) / 2 : (upper ? FlowLayout.rowCentres.0 : FlowLayout.rowCentres.1) * 2
            let cx = Float(w) / 2
            let fy = (Float(py) + 0.5 - cy) / s + cy - 0.5
            for px in 0..<w {
                var d: Float, nx: Float, ny: Float
                if plain {
                    let i = py * w + px
                    d = field.d[i]
                    if d > 0.6 { continue }
                    nx = field.nx[i]
                    ny = field.ny[i]
                } else {
                    let fx = (Float(px) + 0.5 - cx) / s + cx - 0.5
                    let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
                    if ix < 0 || iy < 0 || ix >= w - 1 || iy >= h - 1 { continue }
                    let i = iy * w + ix
                    let near = (fx - Float(ix) < 0.5 ? 0 : 1) + (fy - Float(iy) < 0.5 ? 0 : w)
                    if field.d[i + near] > 1.6 { continue }
                    let tx = fx - Float(ix), ty = fy - Float(iy)
                    let a = (1 - tx) * (1 - ty), b = tx * (1 - ty), c = (1 - tx) * ty, e = tx * ty
                    d = field.d[i] * a + field.d[i + 1] * b + field.d[i + w] * c + field.d[i + w + 1] * e
                    nx = field.nx[i] * a + field.nx[i + 1] * b + field.nx[i + w] * c + field.nx[i + w + 1] * e
                    ny = field.ny[i] * a + field.ny[i + 1] * b + field.ny[i + w] * c + field.ny[i + w + 1] * e
                    d *= s
                }
                d += setup.thinner
                let l = max((nx * nx + ny * ny).squareRoot(), 1e-5)
                let ux = nx / l, uy = ny / l
                // half the pixel's size in the direction of the edge
                let reach = 0.25 * (abs(ux) + abs(uy))
                if d >= reach { continue }
                // light from straight above, and the same light from below
                let lit = min(1, max(0, (abs(uy) - Self.spread) / (1 - Self.spread)))
                // one pixel at the edge looks at a wide strip of the background: several samples, or it sparkles
                let count = d > -1.25 ? 6 : (d > -3.5 ? 3 : 1)
                let width = 2 * reach / Float(count)
                let started = x.count
                for k in 0..<count {
                    let o = (Float(k) + 0.5) * width - reach
                    let depth = -(d + o)
                    let inside = min(1, max(0, 0.5 + depth / width))
                    if inside <= 0 { continue }
                    let t = min(1, max(0, depth / Self.lensDepth))
                    let shift = lens * (1 - (t * (2 - t)).squareRoot())
                    x.append((Float(px) + 0.5) / 2 + ux * o - shift * nx - 0.5)
                    y.append((Float(py) + 0.5) / 2 + uy * o - shift * ny - 0.5)
                    cover.append(inside / Float(count))
                    rim.append(lit * min(1, max(0, (setup.rim - depth) / width + 0.5)))
                }
                if x.count > started {
                    index.append(Int32(py * w + px))
                    first.append(Int32(started))
                }
            }
        }
        first.append(Int32(x.count))
    }
}
