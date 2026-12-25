import Foundation

/// The moving light: a small fluid simulation (81 x 98 cells), stirred by five invisible blobs.
/// One of them carries the colour. 30 steps per second.
final class FlowLight {
    static let w = 81, h = 98, dw = 162, dh = 197
    private static let row = w + 2, cells = (w + 2) * (h + 2), pixels = dw * dh

    /// amount of colour (red and blue part)
    private(set) var red: UnsafeMutablePointer<Float>
    private(set) var blue: UnsafeMutablePointer<Float>
    private var red2: UnsafeMutablePointer<Float>
    private var blue2: UnsafeMutablePointer<Float>
    private var ux: UnsafeMutablePointer<Float>
    private var uy: UnsafeMutablePointer<Float>
    private var vx: UnsafeMutablePointer<Float>
    private var vy: UnsafeMutablePointer<Float>
    private var bx: UnsafeMutablePointer<Float>
    private var by: UnsafeMutablePointer<Float>
    private var p: UnsafeMutablePointer<Float>
    private var p2: UnsafeMutablePointer<Float>
    private var c1: UnsafeMutablePointer<Float>
    private var c2: UnsafeMutablePointer<Float>
    private let all: [UnsafeMutablePointer<Float>]

    private var frame = 0
    private var time: Float = 0
    private var head: V2?
    private var last: [V2] = []

    private struct Stirrer {
        var push, radius, speed, phase, sinPhase: Float
        var frequency, amplitude, centre: V2
    }

    private static let stirrers: [Stirrer] = [
        Stirrer(push: 22.385, radius: 0.76, speed: 0.07, phase: 0, sinPhase: 1.5708,
                frequency: V2(3, 2), amplitude: V2(0.2, 0.2), centre: V2(0.21, 0.21)),
        Stirrer(push: 10.585, radius: 0.75, speed: -0.04, phase: 1.347198, sinPhase: 1.5708,
                frequency: V2(3, 4), amplitude: V2(0.2, 0.2), centre: V2(0, 0.8)),
        Stirrer(push: 15.385, radius: 0.54, speed: 0.05, phase: 2.694395, sinPhase: 9.424778,
                frequency: V2(5, 4), amplitude: V2(0.2, 0.2), centre: V2(0.61, 0.73)),
        Stirrer(push: 19.785, radius: 0.48, speed: -0.09, phase: 4.041593, sinPhase: 2.356194,
                frequency: V2(1, 2), amplitude: V2(0.25, 0.25), centre: V2(0.65, 0.51)),
    ]
    private static let aspect = V2(1, 162.0 / 197.0)
    private static let narrow: Float = 0.8214286

    init() {
        func make(_ n: Int) -> UnsafeMutablePointer<Float> {
            let q = UnsafeMutablePointer<Float>.allocate(capacity: n)
            q.initialize(repeating: 0, count: n)
            return q
        }
        red = make(Self.pixels); blue = make(Self.pixels); red2 = make(Self.pixels); blue2 = make(Self.pixels)
        ux = make(Self.cells); uy = make(Self.cells); vx = make(Self.cells); vy = make(Self.cells)
        bx = make(Self.cells); by = make(Self.cells); p = make(Self.cells); p2 = make(Self.cells)
        c1 = make(Self.cells); c2 = make(Self.cells)
        all = [red, blue, red2, blue2, ux, uy, vx, vy, bx, by, p, p2, c1, c2]
    }

    deinit { for q in all { q.deallocate() } }

    // MARK: one step

    /// `wrist`: tilt of the wrist (-1...1 per axis). `speed`: 1 awake, towards 0 for always-on.
    /// `speed`: 0 = the light stands still. `centre`: how far the main blob is on its way to the middle (0...1).
    /// `turn`: angle by which the last two blobs are turned around the middle.
    func step(wrist: V2 = V2(0, 0), speed: Float = 1, centre: Float = 0, turn: Float = 0) {
        frame += 1
        let dt = max(0.0001, speed / 30)
        time += dt
        let tilt = wrist * Self.aspect

        // where the blobs are, and how fast they move
        let angle = Float(frame % 360) / 30 * 0.5235988
        let round = Self.clamp01(V2(0.5, 0.5) + Self.aspect * V2(sin(angle), -cos(angle)) * 0.17 - tilt * 0.38)
        let goal = round + (V2(0.5, 0.5) - round) * centre
        let smoothed = head.map { $0 + (goal - $0) * 0.5 } ?? goal
        head = smoothed
        var points = [smoothed], pushes: [Float] = [38.5], radii: [Float] = [0.2125]
        for s in Self.stirrers {
            let th = time * s.speed + s.phase
            let swing = V2(sin(s.sinPhase + s.frequency.x * th), sin(s.frequency.y * th))
            var place = Self.clamp01(s.centre + tilt * 0.2 + s.amplitude * swing)
            if turn != 0, points.count > 2 {
                let q = place * 2 - 1, c = cos(turn), n = sin(turn)
                place = V2(q.x * c - q.y * n, q.x * n + q.y * c) * 0.5 + 0.5
            }
            points.append(place)
            pushes.append(s.push)
            radii.append(s.radius)
        }
        if last.isEmpty { last = points }
        let follow = speed * speed * (3 - 2 * speed)
        var velocity: [V2] = []
        for i in 0..<points.count {
            let now = last[i] + (points[i] - last[i]) * follow
            velocity.append((now - last[i]) / dt * pushes[i])
            last[i] = now
        }

        flow(dt, velocity: velocity, radii: radii)
        colour(dt, speed: speed)
    }

    private func flow(_ dt: Float, velocity: [V2], radii: [Float]) {
        let w = Self.w, h = Self.h, row = Self.row
        // carried along by itself
        edges(ux, uy)
        let fade = 1 / (1 + 0.38 * dt)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y + 1) * row + x + 1
                let fx = min(Float(w - 1), max(0, Float(x) - dt * ux[i])), fy = min(Float(h - 1), max(0, Float(y) - dt * uy[i]))
                let ix = Int(fx), iy = Int(fy), tx = fx - Float(ix), ty = fy - Float(iy)
                let j = (iy + 1) * row + ix + 1
                let a = (1 - tx) * (1 - ty), b = tx * (1 - ty), c = (1 - tx) * ty, d = tx * ty
                vx[i] = (ux[j] * a + ux[j + 1] * b + ux[j + row] * c + ux[j + row + 1] * d) * fade
                vy[i] = (uy[j] * a + uy[j + 1] * b + uy[j + row] * c + uy[j + row + 1] * d) * fade
            }
        }
        swap(&ux, &vx)
        swap(&uy, &vy)
        walls()

        // small swirls stay alive
        edges(ux, uy)
        for y in 1...h {
            for i in (y * row + 1)...(y * row + w) {
                c1[i] = 0.5 * ((uy[i + 1] - uy[i - 1]) - (ux[i + row] - ux[i - row]))
                c2[i] = abs(c1[i])
            }
        }
        edges(c2)
        for y in 1...h {
            for i in (y * row + 1)...(y * row + w) {
                let gx = 0.5 * (c2[i + 1] - c2[i - 1]), gy = 0.5 * (c2[i + row] - c2[i - row])
                let k = 0.73 * c1[i] / 30 / ((gx * gx + gy * gy).squareRoot() + 0.0001)
                ux[i] += k * gx
                uy[i] -= k * gy
            }
        }
        walls()

        // thickness
        let alpha = 1 / (6.9 * dt), beta = 1 / (4 + alpha)
        bx.update(from: ux, count: Self.cells)
        by.update(from: uy, count: Self.cells)
        for _ in 0..<20 {
            edges(ux, uy)
            relax(ux, vx, bx, alpha, beta)
            relax(uy, vy, by, alpha, beta)
            swap(&ux, &vx)
            swap(&uy, &vy)
        }
        walls()

        // the blobs push
        for k in 0..<velocity.count {
            let c = last[k], r = radii[k], q = velocity[k]
            for y in 0..<h {
                let ey = (Float(y) + 0.5) / Float(h) - c.y
                for x in 0..<w {
                    let ex = ((Float(x) + 0.5) / Float(w) - c.x) * Self.narrow
                    let s = min(1, max(0, (1 - (ex * ex + ey * ey).squareRoot() / r) * 0.66667))
                    let m = s * s * (3 - 2 * s)
                    let i = (y + 1) * row + x + 1
                    ux[i] += m * q.x
                    uy[i] += m * q.y
                }
            }
        }
        walls()

        // nothing piles up: pressure evens the flow out
        edges(ux, uy)
        for y in 1...h {
            for i in (y * row + 1)...(y * row + w) {
                c1[i] = 0.5 * ((ux[i + 1] - ux[i - 1]) + (uy[i + row] - uy[i - row]))
            }
        }
        for _ in 0..<20 {
            edges(p)
            relax(p, p2, c1, -1, 0.25)
            swap(&p, &p2)
        }
        let top = row + 1, bottom = h * row + 1
        // the outer cells copy their inner neighbours: columns first, then rows, as measured
        for x in 0..<w { c2[x] = p[top + row + x]; c2[x + w] = p[bottom - row + x] }
        for y in 1...h { p[y * row + 1] = p[y * row + 2]; p[y * row + w] = p[y * row + w - 1] }
        for x in 0..<w { p[top + x] = c2[x]; p[bottom + x] = c2[x + w] }
        edges(p)
        for y in 1...h {
            for i in (y * row + 1)...(y * row + w) {
                ux[i] -= 0.5 * (p[i + 1] - p[i - 1])
                uy[i] -= 0.5 * (p[i + row] - p[i - row])
            }
        }
        walls()
        edges(ux, uy)
    }

    private func colour(_ dt: Float, speed: Float) {
        let dw = Self.dw, dh = Self.dh, row = Self.row
        let fade = 1 / (1 + 0.75 * dt)
        let kx = dt * Float(dw) / Float(Self.w), ky = dt * Float(dh) / Float(Self.h)
        let stepY = Float(Self.h) / Float(dh)
        for y in 0..<dh {
            let gy = min(Float(Self.h - 1), max(0, (Float(y) + 0.5) * stepY - 0.5))
            let jy = Int(gy), sy = gy - Float(jy)
            for x in 0..<dw {
                let gx = min(Float(Self.w - 1), max(0, (Float(x) + 0.5) * 0.5 - 0.5))
                let jx = Int(gx), sx = gx - Float(jx)
                let j = (jy + 1) * row + jx + 1
                let a = (1 - sx) * (1 - sy), b = sx * (1 - sy), c = (1 - sx) * sy, d = sx * sy
                let u = ux[j] * a + ux[j + 1] * b + ux[j + row] * c + ux[j + row + 1] * d
                let v = uy[j] * a + uy[j + 1] * b + uy[j + row] * c + uy[j + row + 1] * d
                let i = y * dw + x
                red2[i] = Self.sample(red, Float(x) - kx * u, Float(y) - ky * v) * fade
                blue2[i] = Self.sample(blue, Float(x) - kx * u, Float(y) - ky * v) * fade
            }
        }
        swap(&red, &red2)
        swap(&blue, &blue2)

        let c = last[0]
        let addRed = 0.1 + speed * (0.03 + 0.03 * sin(0.376991 * time))
        let addBlue = 0.1 + speed * (0.03 + 0.03 * sin(0.942478 * time + 0.371))
        for y in 0..<dh {
            let ey = (Float(y) + 0.5) / Float(dh) - c.y
            if abs(ey) >= 0.425 { continue }
            for x in 0..<dw {
                let ex = ((Float(x) + 0.5) / Float(dw) - c.x) * Self.narrow
                let s = min(1, max(0, (1 - (ex * ex + ey * ey).squareRoot() / 0.425) * 0.66667))
                let m = s * s * (3 - 2 * s)
                let i = y * dw + x
                red[i] += m * addRed
                blue[i] += m * addBlue
            }
        }
    }

    // MARK: helpers

    @inline(__always) private static func clamp01(_ a: V2) -> V2 {
        V2(min(1, max(0, a.x)), min(1, max(0, a.y)))
    }

    /// smooth look-up in a 162 x 197 picture, held at the edges
    @inline(__always) static func sample(_ q: UnsafeMutablePointer<Float>, _ x: Float, _ y: Float) -> Float {
        let fx = min(Float(dw - 1), max(0, x)), fy = min(Float(dh - 1), max(0, y))
        let ix = min(dw - 2, Int(fx)), iy = min(dh - 2, Int(fy))
        let tx = fx - Float(ix), ty = fy - Float(iy)
        let i = iy * dw + ix
        let a = q[i] + (q[i + 1] - q[i]) * tx
        let b = q[i + dw] + (q[i + dw + 1] - q[i + dw]) * tx
        return a + (b - a) * ty
    }

    @inline(__always) private func relax(_ q: UnsafeMutablePointer<Float>, _ out: UnsafeMutablePointer<Float>,
                                         _ b: UnsafeMutablePointer<Float>, _ alpha: Float, _ beta: Float) {
        let row = Self.row
        for y in 1...Self.h {
            for i in (y * row + 1)...(y * row + Self.w) {
                out[i] = (q[i - 1] + q[i + 1] + q[i - row] + q[i + row] + alpha * b[i]) * beta
            }
        }
    }

    /// copies the outer cells into the margin around them
    private func edges(_ q: UnsafeMutablePointer<Float>) {
        let row = Self.row, w = Self.w, h = Self.h
        for y in 1...h {
            q[y * row] = q[y * row + 1]
            q[y * row + w + 1] = q[y * row + w]
        }
        for x in 0..<row {
            q[x] = q[row + x]
            q[(h + 1) * row + x] = q[h * row + x]
        }
    }

    private func edges(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>) {
        edges(a)
        edges(b)
    }

    /// the flow bounces off the edge of the screen
    private func walls() {
        wall(ux)
        wall(uy)
    }

    private func wall(_ q: UnsafeMutablePointer<Float>) {
        let row = Self.row, w = Self.w, h = Self.h
        for x in 0..<w {
            c2[x] = -q[2 * row + 1 + x]
            c2[x + w] = -q[(h - 1) * row + 1 + x]
        }
        for y in 1...h {
            q[y * row + 1] = -q[y * row + 2]
            q[y * row + w] = -q[y * row + w - 1]
        }
        for x in 0..<w {
            q[row + 1 + x] = c2[x]
            q[h * row + 1 + x] = c2[x + w]
        }
        q[row + 1] = 0
        q[row + w] = 0
        q[h * row + 1] = 0
        q[h * row + w] = 0
    }
}
