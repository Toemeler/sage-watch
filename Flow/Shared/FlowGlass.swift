import Foundation

/// What each glass pixel shows: where the lens looks, how blurred, how much of the pixel is glass, how bright the rim is.
struct FlowGlass {
    struct Setup: Equatable {
        /// size of the upper and lower row (1 awake, 0.95 always-on)
        var rows = V2(1, 1)
        /// width of the bright rim in points
        var rim: Float = 1.5
        /// Light mode (LightPicture.swift), only drawn by FlowCore.c: the point `from` moves to `to`, and around it the digits
        /// become `small` times as large. In pixels.
        var small: Float = 1
        var from = V2(0, 0)
        var to = V2(0, 0)
        /// how milky the small glass is
        var haze: Float = 0
    }

    /// per glass pixel: its place, where it looks (pixels), the blur level (0 = sharp, 1 = half size, 2 = quarter size),
    /// how much it covers, how bright its rim is
    private(set) var index: [Int32] = []
    private(set) var x: [Float] = []
    private(set) var y: [Float] = []
    private(set) var level: [Float] = []
    private(set) var cover: [Float] = []
    private(set) var rim: [Float] = []

    static let lensDepth: Float = 11
    /// cos 70 degrees: how far around the edge the light from above (and below) reaches
    static let spread: Float = 0.34202

    mutating func build(_ field: FlowField, _ setup: Setup) {
        index.removeAll(keepingCapacity: true)
        x.removeAll(keepingCapacity: true)
        y.removeAll(keepingCapacity: true)
        level.removeAll(keepingCapacity: true)
        cover.removeAll(keepingCapacity: true)
        rim.removeAll(keepingCapacity: true)
        if setup.rows == V2(1, 1) {
            collect(field.d, field.nx, field.ny, lens: field.style.lens, rim: setup.rim)
        } else {
            let n = FlowField.width * FlowField.height
            let all = UnsafeMutablePointer<Float>.allocate(capacity: 3 * n)
            defer { all.deallocate() }
            Self.shrink(field, setup.rows, into: all, all + n, all + 2 * n)
            collect(all, all + n, all + 2 * n, lens: field.style.lens, rim: setup.rim)
        }
    }

    /// the same digits in another size: each row around its own middle
    private static func shrink(_ field: FlowField, _ rows: V2, into d: UnsafeMutablePointer<Float>,
                               _ nx: UnsafeMutablePointer<Float>, _ ny: UnsafeMutablePointer<Float>) {
        let w = FlowField.width, h = FlowField.height
        d.initialize(repeating: FlowField.far, count: w * h)
        nx.initialize(repeating: 0, count: w * h)
        ny.initialize(repeating: 0, count: w * h)
        let cx = Float(w) / 2
        for py in 0..<h {
            let upper = field.single || Float(py) < Float(h) / 2
            let s = upper ? rows.x : rows.y
            let cy = field.single ? Float(h) / 2 : (upper ? FlowLayout.rowCentres.0 : FlowLayout.rowCentres.1) * 2
            let fy = (Float(py) + 0.5 - cy) / s + cy - 0.5
            let iy = Int(fy.rounded(.down))
            if iy < 0 || iy >= h - 1 { continue }
            let ty = fy - Float(iy)
            for px in 0..<w {
                let fx = (Float(px) + 0.5 - cx) / s + cx - 0.5
                let ix = Int(fx.rounded(.down))
                if ix < 0 || ix >= w - 1 { continue }
                let i = iy * w + ix, tx = fx - Float(ix)
                let a = (1 - tx) * (1 - ty), b = tx * (1 - ty), c = (1 - tx) * ty, e = tx * ty
                let v = (field.d[i] * a + field.d[i + 1] * b + field.d[i + w] * c + field.d[i + w + 1] * e) * s
                if v > 1.6 { continue }
                let u = field.nx[i] * a + field.nx[i + 1] * b + field.nx[i + w] * c + field.nx[i + w + 1] * e
                let q = field.ny[i] * a + field.ny[i + 1] * b + field.ny[i + w] * c + field.ny[i + w + 1] * e
                let l = max((u * u + q * q).squareRoot(), 1e-9)
                let o = py * w + px
                d[o] = v
                nx[o] = u / l
                ny[o] = q / l
            }
        }
    }

    private mutating func collect(_ d: UnsafePointer<Float>, _ nx: UnsafePointer<Float>, _ ny: UnsafePointer<Float>, lens: Float, rim edge: Float) {
        let w = FlowField.width, h = FlowField.height
        @inline(__always) func unit(_ v: Float) -> Float { min(1, max(0, v)) }
        for py in 0..<h {
            for px in 0..<w {
                let i = py * w + px, e = d[i]
                if e > 0.8 { continue }
                // how much the distance changes inside this block of 2 x 2 pixels
                let across = py * w + (px & ~1), down = (py & ~1) * w + px
                let soft = max(abs(d[across + 1] - d[across]) + abs(d[down + w] - d[down]), 1e-4)
                let part = unit(0.5 - e / soft)
                if part <= 0 { continue }
                let t = unit(-e / Self.lensDepth)
                let shift = -lens * (1 - (t * (2 - t)).squareRoot())
                // the farther the lens reaches, the sharper the picture
                let at = shift + e
                let radius = 2 * (1 - 0.75 * unit((100 - at) / 180) + 0.75 * unit((at + 80) / 89))
                let up = unit((-ny[i] - Self.spread) / (1 - Self.spread)), below = unit((ny[i] - Self.spread) / (1 - Self.spread))
                index.append(Int32(i))
                x.append(Float(px) + 2 * shift * nx[i])
                y.append(Float(py) + 2 * shift * ny[i])
                level.append(max(0, log2(radius < 2 ? radius * 0.5 + 1 : radius)))
                cover.append(part)
                rim.append(unit((e + edge) / soft + 0.5) * (up + below))
            }
        }
    }
}

/// The background in half and quarter size, each a little softer: what the glass looks at.
final class FlowLevels {
    static let w0 = FlowField.width, h0 = FlowField.height
    static let w1 = w0 / 2, h1 = h0 / 2, w2 = w1 / 2, h2 = h1 / 2

    let one = UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity: w1 * h1)
    let two = UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity: w2 * h2)
    private let rough = UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity: w1 * h1)

    init() {
        one.initialize(repeating: SIMD4(repeating: 0), count: Self.w1 * Self.h1)
        two.initialize(repeating: SIMD4(repeating: 0), count: Self.w2 * Self.h2)
        rough.initialize(repeating: SIMD4(repeating: 0), count: Self.w1 * Self.h1)
    }

    deinit {
        one.deallocate()
        two.deallocate()
        rough.deallocate()
    }

    /// `picture`: red, green, blue, unused (one byte each)
    func build(_ picture: UnsafePointer<UInt32>) {
        for y in 0..<Self.h1 {
            let a = picture + 2 * y * Self.w0, b = a + Self.w0
            for x in 0..<Self.w1 {
                let p = a[2 * x], q = a[2 * x + 1], r = b[2 * x], s = b[2 * x + 1]
                let mask: UInt32 = 0x00FF_00FF
                let rb = (p & mask) + (q & mask) + (r & mask) + (s & mask)
                let g = ((p >> 8) & 0xFF) + ((q >> 8) & 0xFF) + ((r >> 8) & 0xFF) + ((s >> 8) & 0xFF)
                rough[y * Self.w1 + x] = SIMD4(Float(rb & 0xFFFF), Float(g), Float(rb >> 16), 0) * 0.25
            }
        }
        Self.soften(rough, into: one, Self.w1, Self.h1)
        for y in 0..<Self.h2 {
            let a = one + 2 * y * Self.w1, b = a + Self.w1
            for x in 0..<Self.w2 {
                let upper: SIMD4<Float> = a[2 * x] + a[2 * x + 1]
                let lower: SIMD4<Float> = b[2 * x] + b[2 * x + 1]
                rough[y * Self.w2 + x] = (upper + lower) * 0.25
            }
        }
        Self.soften(rough, into: two, Self.w2, Self.h2)
    }

    /// 13 neighbours in the shape of a diamond
    private static func soften(_ a: UnsafePointer<SIMD4<Float>>, into o: UnsafeMutablePointer<SIMD4<Float>>, _ w: Int, _ h: Int) {
        for y in 0..<h {
            let r0 = a + y * w
            let u1 = a + max(0, y - 1) * w, u2 = a + max(0, y - 2) * w
            let d1 = a + min(h - 1, y + 1) * w, d2 = a + min(h - 1, y + 2) * w
            for x in 0..<w {
                let l = max(0, x - 1), l2 = max(0, x - 2), r = min(w - 1, x + 1), r2 = min(w - 1, x + 2)
                let side: SIMD4<Float> = r0[l] + r0[r]
                let near: SIMD4<Float> = side + u1[x] + d1[x]
                let above: SIMD4<Float> = u1[l] + u1[r]
                let corner: SIMD4<Float> = above + d1[l] + d1[r]
                let wide: SIMD4<Float> = r0[l2] + r0[r2]
                let far: SIMD4<Float> = wide + u2[x] + d2[x]
                var sum: SIMD4<Float> = r0[x] * 0.105469
                sum += near * 0.0902099
                sum += corner * 0.0770874
                sum += far * 0.0563354
                o[y * w + x] = sum
            }
        }
    }

    /// colour (0...255) at a place given in pixels of the full picture
    @inline(__always) static func read(_ q: UnsafePointer<SIMD4<Float>>, _ w: Int, _ h: Int, _ size: Float, _ x: Float, _ y: Float) -> SIMD4<Float> {
        let fx = min(Float(w - 1), max(0, (x + 0.5) * size - 0.5)), fy = min(Float(h - 1), max(0, (y + 0.5) * size - 0.5))
        let ix = min(w - 2, Int(fx)), iy = min(h - 2, Int(fy))
        let tx = fx - Float(ix), ty = fy - Float(iy)
        let i = iy * w + ix
        let a = q[i] + (q[i + 1] - q[i]) * tx
        let b = q[i + w] + (q[i + w + 1] - q[i + w]) * tx
        return a + (b - a) * ty
    }

    @inline(__always) static func colour(_ p: UInt32) -> SIMD4<Float> {
        SIMD4(Float(p & 255), Float((p >> 8) & 255), Float((p >> 16) & 255), 0)
    }

    @inline(__always) static func read(_ q: UnsafePointer<UInt32>, _ x: Float, _ y: Float) -> SIMD4<Float> {
        let fx = min(Float(w0 - 1), max(0, x)), fy = min(Float(h0 - 1), max(0, y))
        let ix = min(w0 - 2, Int(fx)), iy = min(h0 - 2, Int(fy))
        let tx = fx - Float(ix), ty = fy - Float(iy)
        let i = iy * w0 + ix
        let p = colour(q[i]), r = colour(q[i + w0])
        let a = p + (colour(q[i + 1]) - p) * tx
        let b = r + (colour(q[i + w0 + 1]) - r) * tx
        return a + (b - a) * ty
    }
}

extension FlowGlass {
    /// Paints the digits over `out`. `ink`: how solid the glass is (0...1).
    func paint(over out: UnsafeMutablePointer<UInt32>, picture: UnsafePointer<UInt32>, levels: FlowLevels, ink: Float) {
        guard ink > 0 else { return }
        let white = SIMD4<Float>(repeating: 255), zero = SIMD4<Float>(repeating: 0)
        let one = UnsafePointer(levels.one), two = UnsafePointer(levels.two)
        let w1 = FlowLevels.w1, h1 = FlowLevels.h1, w2 = FlowLevels.w2, h2 = FlowLevels.h2
        for k in 0..<index.count {
            let px = x[k], py = y[k], l = level[k]
            let half = FlowLevels.read(one, w1, h1, 0.5, px, py)
            var c: SIMD4<Float>
            if l < 1 {
                let sharp = FlowLevels.read(picture, px, py)
                c = sharp + (half - sharp) * l
            } else {
                let quarter = FlowLevels.read(two, w2, h2, 0.25, px, py)
                c = half + (quarter - half) * min(1, l - 1)
            }
            // the glass lifts dark light to 0.1, stretches bright light to 1.2 and makes colours stronger
            let grey: Float = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
            let base: Float = 25.5 + 1.1 * grey
            c = ((c - grey) * 1.2 + base).clamped(lowerBound: zero, upperBound: white)
            c += (white - c) * min(1, rim[k])
            let i = Int(index[k]), part = cover[k] * ink
            if part < 0.999 {
                let under = FlowLevels.colour(out[i])
                c = under + (c - under) * part
            }
            out[i] = FlowRenderer.pack(c)
        }
    }
}
