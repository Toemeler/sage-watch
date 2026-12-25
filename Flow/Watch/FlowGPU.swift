#if FLOW_METER
import SpriteKit
import SwiftUI

/// An experiment, only in the test build: the processor calculates the moving light, the graphics chip makes the picture.
/// watchOS has no Metal for apps, but SpriteKit takes a small program for each pixel (SKShader). Same formulas as FlowCore.c.
final class FlowStage: SKScene {
    private static let half: Int32 = 0x5247_6841   // four 16-bit numbers per place
    private let light = FlowLight()
    private let amounts = SKMutableTexture(size: CGSize(width: FlowLight.dw, height: FlowLight.dh), pixelFormat: half)
    private let shape = SKMutableTexture(size: CGSize(width: FlowField.width, height: FlowField.height), pixelFormat: half)
    private let colours = SKMutableTexture(size: CGSize(width: FlowRamp.steps, height: 2), pixelFormat: half)
    private var shown: FlowTime?

    override init() {
        super.init(size: CGSize(width: 162, height: 197))
        scaleMode = .fill
        backgroundColor = .black
        for _ in 0..<75 { light.step() }
        for t in [amounts, shape] { t.filteringMode = .linear }
        colours.filteringMode = .nearest
        let screen = SKSpriteNode(color: .black, size: size)
        screen.position = CGPoint(x: 81, y: 98.5)
        screen.shader = SKShader(source: Self.program, uniforms: [
            SKUniform(name: "u_light", texture: amounts), SKUniform(name: "u_shape", texture: shape), SKUniform(name: "u_colours", texture: colours),
        ])
        addChild(screen)
        paint()
    }

    required init?(coder: NSCoder) { nil }

    override func update(_ currentTime: TimeInterval) {
        let began = FlowMeter.thread
        light.step()
        let lit = FlowMeter.thread
        let q = light.colour, row = Int(flow_fluid_stride)
        write(amounts) { out in
            for y in 0..<FlowLight.dh {
                for x in 0..<FlowLight.dw {
                    let i = 2 * (y * row + x)
                    out[y * FlowLight.dw + x] = SIMD4(Float16(q[i]), Float16(q[i + 1]), 0, 1)
                }
            }
        }
        let now = FlowTime(Date())
        if now != shown {
            shown = now
            let f = FlowField(hour: now.hour, minute: now.minute, style: .one)
            write(shape) { out in
                for i in 0..<(FlowField.width * FlowField.height) { out[i] = SIMD4(Float16(f.d[i]), Float16(f.nx[i]), Float16(f.ny[i]), 1) }
            }
        }
        FlowMeter.shared.frame(light: lit - began, picture: FlowMeter.thread - lit)
    }

    private func write(_ texture: SKMutableTexture, _ fill: @escaping (UnsafeMutablePointer<SIMD4<Float16>>) -> Void) {
        texture.modifyPixelData { bytes, _ in
            if let bytes { fill(bytes.assumingMemoryBound(to: SIMD4<Float16>.self)) }
        }
    }

    /// row 0: the light itself, row 1: seen through the glass
    private func paint() {
        let ramp = FlowRamp(FlowColor.all[FlowColor.index(of: FlowColor.standard)].active)
        write(colours) { out in
            for (i, v) in ramp.values.enumerated() {
                let c = SIMD3(FlowRamp.display(v.x), FlowRamp.display(v.y), FlowRamp.display(v.z))
                let y: Float = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
                let g = ((c - y) * 1.2 + (0.1 + 1.1 * y)).clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1))
                out[i] = SIMD4(Float16(c.x), Float16(c.y), Float16(c.z), 1)
                out[FlowRamp.steps + i] = SIMD4(Float16(g.x), Float16(g.y), Float16(g.z), 1)
            }
        }
    }

    private static let program = """
    float shade(vec2 p) {
        vec2 size = vec2(324.0, 394.0);
        vec2 q = (p * size + 4.0) / (size + 8.0);
        vec4 a = texture2D(u_light, q);
        float h = (a.r - a.g) * 0.5 * clamp(1.0 - 0.6001 * (a.r + a.g), 0.0, 1.0);
        vec2 e = 5.0 * sqrt(max(vec2(0.0), 1.0 - abs(2.0 * q - 1.0)));
        return clamp(texture2D(u_light, q + vec2(e.x, -e.y) * h).r, 0.0, 1.0);
    }

    vec3 colour(vec2 p, float row) {
        return texture2D(u_colours, vec2((shade(p) * 511.0 + 0.5) / 512.0, row)).rgb;
    }

    void main() {
        vec2 points = vec2(162.0, 197.0);
        vec2 p = vec2(v_tex_coord.x, 1.0 - v_tex_coord.y);
        vec4 s = texture2D(u_shape, p);
        float d = s.r;
        float l = max(length(s.gb), 0.00001);
        vec2 u = s.gb / l;
        float reach = 0.25 * (abs(u.x) + abs(u.y));
        vec3 c = vec3(0.0);
        float covered = 0.0;
        if (d < reach) {
            float lit = clamp((abs(u.y) - 0.34202) / 0.65798, 0.0, 1.0);
            float count = d > -1.25 ? 6.0 : (d > -3.5 ? 3.0 : 1.0);
            float wide = 2.0 * reach / count;
            for (float k = 0.0; k < count; k += 1.0) {
                float o = (k + 0.5) * wide - reach;
                float depth = -(d + o);
                float inside = clamp(0.5 + depth / wide, 0.0, 1.0);
                if (inside > 0.0) {
                    float t = clamp(depth / 11.0, 0.0, 1.0);
                    float shift = 75.0 * (1.0 - sqrt(t * (2.0 - t)));
                    vec2 at = p + (u * o - shift * s.gb) / points;
                    vec3 g = colour(at, 0.75);
                    if (count < 2.0) {
                        vec2 near = vec2(0.5, 0.5) / points;
                        g = (g + colour(at + vec2(near.x, 0.0), 0.75) + colour(at - vec2(0.0, near.y), 0.75) + colour(at + vec2(-near.x, near.y), 0.75)) * 0.25;
                    }
                    float rim = lit * clamp((1.5 - depth) / wide + 0.5, 0.0, 1.0);
                    c += mix(g, vec3(1.0), rim) * (inside / count);
                    covered += inside / count;
                }
            }
        }
        if (covered < 0.999) { c += colour(p, 0.25) * (1.0 - covered); }
        gl_FragColor = vec4(c, 1.0);
    }
    """
}

struct FlowGPUFace: View {
    @State private var stage = FlowStage()

    var body: some View {
        SpriteView(scene: stage, preferredFramesPerSecond: 30).ignoresSafeArea()
    }
}
#endif
