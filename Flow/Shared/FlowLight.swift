import Foundation

/// The moving light: a small fluid simulation (81 x 98 cells), stirred by five invisible blobs.
/// One of them carries the colour. 30 steps per second. The arithmetic is in FlowCore.c.
final class FlowLight {
    static let w = 81, h = 98, dw = 162, dh = 197

    private let fluid = flow_fluid_make()
    private var frame = 0
    private var time: Float = 0
    private var head: V2?
    private var last: [V2] = []
    private var blobs = [FlowBlob](repeating: FlowBlob(), count: 5)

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

    deinit {
        flow_fluid_free(fluid)
        plane.deallocate()
    }

    /// amount of red and blue light, alternating, `flow_fluid_stride` places per row
    var colour: UnsafePointer<Float> { flow_fluid_colour(fluid) }

    // MARK: one step

    /// `wrist`: tilt of the wrist (-1...1 per axis). `speed`: 1 awake, towards 0 for always-on.
    func step(wrist: V2 = V2(0, 0), speed: Float = 1) {
        frame += 1
        let dt = max(0.0001, speed / 30)
        time += dt
        let tilt = wrist * Self.aspect
        let follow = speed * speed * (3 - 2 * speed)

        // where the blobs are, and how fast they move
        let angle = Float(frame % 360) / 30 * 0.5235988
        let goal = Self.clamp01(V2(0.5, 0.5) + Self.aspect * V2(sin(angle), -cos(angle)) * 0.17 - tilt * 0.38)
        let smoothed = head.map { $0 + (goal - $0) * 0.5 } ?? goal
        head = smoothed
        place(0, smoothed, push: 38.5, radius: 0.2125, follow, dt)
        for (i, s) in Self.stirrers.enumerated() {
            let th = time * s.speed + s.phase
            let swing = V2(sin(s.sinPhase + s.frequency.x * th), sin(s.frequency.y * th))
            place(i + 1, Self.clamp01(s.centre + tilt * 0.2 + s.amplitude * swing), push: s.push, radius: s.radius, follow, dt)
        }
        flow_fluid_step(fluid, dt, blobs, Int32(blobs.count),
                        0.1 + speed * (0.03 + 0.03 * sin(0.376991 * time)),
                        0.1 + speed * (0.03 + 0.03 * sin(0.942478 * time + 0.371)))
    }

    private func place(_ i: Int, _ goal: V2, push: Float, radius: Float, _ follow: Float, _ dt: Float) {
        if last.count <= i { last.append(goal) }
        let now = last[i] + (goal - last[i]) * follow
        let velocity = (now - last[i]) / dt * push
        last[i] = now
        blobs[i] = FlowBlob(x: now.x, y: now.y, push_x: velocity.x, push_y: velocity.y, radius: radius)
    }

    @inline(__always) private static func clamp01(_ a: V2) -> V2 {
        V2(min(1, max(0, a.x)), min(1, max(0, a.y)))
    }

    // MARK: for the tests

    private let plane = UnsafeMutablePointer<Float>.allocate(capacity: FlowLight.dw * FlowLight.dh)
    private var planeFrame = -1

    /// amount of red light, 162 x 197 places without gaps
    var red: UnsafeMutablePointer<Float> {
        if planeFrame != frame {
            planeFrame = frame
            let q = colour, row = Int(flow_fluid_stride)
            for y in 0..<Self.dh {
                for x in 0..<Self.dw { plane[y * Self.dw + x] = q[2 * (y * row + x)] }
            }
        }
        return plane
    }
}
