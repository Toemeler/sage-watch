import CoreGraphics
import Foundation

/// What the face looks like. Two of each so that turning the crown can blend from one option to the next.
struct FlowLook: Equatable {
    var style: FlowStyle = .one
    var nextStyle: FlowStyle = .one
    var styleBlend: Float = 0
    /// 0 = background on, 1 = black except for the digits
    var cover: Float = 0
    var color = FlowColor.index(of: FlowColor.standard)
    var nextColor = FlowColor.index(of: FlowColor.standard)
    var colorBlend: Float = 0

    /// the style's thinnest moment is halfway, there the digits change over
    var shownStyle: FlowStyle { styleBlend < 0.5 ? style : nextStyle }
    var thinner: Float { style == nextStyle ? 0 : 4.5 * sin(Float.pi * min(1, max(0, styleBlend))) }
}

/// The colours of a look, ready to use per pixel.
private struct FlowTable {
    /// 0...255, background
    var back: [SIMD4<Float>] = []
    var packed: [UInt32] = []
    /// 0...255, seen through the glass
    var glass: [SIMD4<Float>] = []

    init(look: FlowLook, dimmed: Float) {
        let a = FlowColor.all[look.color], b = FlowColor.all[look.nextColor]
        func ramp(_ c: FlowColor) -> FlowRamp { FlowRamp(c.active).mixed(with: FlowRamp(c.dimmed), dimmed) }
        let mixed = look.color == look.nextColor || look.colorBlend <= 0 ? ramp(a) : ramp(a).mixed(with: ramp(b), look.colorBlend)
        let shown = (1 - look.cover) * (1 - dimmed)
        for v in mixed.values {
            let c = SIMD3(FlowRamp.display(v.x), FlowRamp.display(v.y), FlowRamp.display(v.z))
            let y: Float = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
            // the glass lifts dark light to 0.1, stretches bright light to 1.2 and makes colours stronger
            let base: Float = 0.1 + 1.1 * y
            let g = (c - y) * 1.2 + base
            glass.append(SIMD4(g.x, g.y, g.z, 0) * 255)
            let q = SIMD4(c.x, c.y, c.z, 0) * (255 * shown)
            back.append(q)
            packed.append(FlowRenderer.pack(q))
        }
    }
}

/// Puts light, glass and colours together into one 324 x 394 picture.
final class FlowRenderer {
    static let width = FlowField.width, height = FlowField.height

    private var amount = [Float](repeating: 0, count: FlowLight.dw * FlowLight.dh)
    private var through = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: FlowLight.dw * FlowLight.dh)
    private var out = [UInt32](repeating: 0, count: FlowField.width * FlowField.height)
    private var glass = FlowGlass()
    private var glassField: FlowField?
    private var glassSetup: FlowGlass.Setup?
    private var table: FlowTable?
    private var tableLook: FlowLook?
    private var tableDimmed: Float = -1
    private let ex: [Float], bendX: [Float], ey: [Float], bendY: [Float]

    init() {
        func bend(_ q: Float) -> Float { 5 * max(0, 1 - abs(2 * q - 1)).squareRoot() }
        let xs = (0..<FlowLight.dw).map { (Float(2 * $0 + 1) + 4) / Float(FlowField.width + 8) }
        let ys = (0..<FlowLight.dh).map { (Float(2 * $0 + 1) + 4) / Float(FlowField.height + 8) }
        ex = xs
        ey = ys
        bendX = xs.map(bend)
        bendY = ys.map(bend)
    }

    @inline(__always) static func pack(_ c: SIMD4<Float>) -> UInt32 {
        let q = c.clamped(lowerBound: SIMD4(repeating: 0), upperBound: SIMD4(repeating: 255)) + 0.5
        return UInt32(q.x) | UInt32(q.y) << 8 | UInt32(q.z) << 16 | 0xFF00_0000
    }

    /// `dimmed`: 0 awake, 1 always-on
    func draw(light: FlowLight, field: FlowField, look: FlowLook, setup: FlowGlass.Setup, dimmed: Float) {
        if glassField !== field || glassSetup != setup {
            glass.build(field, setup)
            glassField = field
            glassSetup = setup
        }
        var colours = look
        colours.style = .one
        colours.nextStyle = .one
        colours.styleBlend = 0
        if table == nil || tableLook != colours || tableDimmed != dimmed {
            table = FlowTable(look: look, dimmed: dimmed)
            tableLook = colours
            tableDimmed = dimmed
        }
        guard let table else { return }
        spread(light, table)
        background(table)
        digits(table)
    }

    /// how much light each point of the half-size picture shows, with the soft colour fringe
    private func spread(_ light: FlowLight, _ table: FlowTable) {
        let w = FlowLight.dw, h = FlowLight.dh
        let red = light.red, blue = light.blue
        amount.withUnsafeMutableBufferPointer { amount in
            through.withUnsafeMutableBufferPointer { through in
                table.glass.withUnsafeBufferPointer { colours in
                    for y in 0..<h {
                        let qy = ey[y], by = bendY[y]
                        for x in 0..<w {
                            let qx = ex[x]
                            let sx = qx * Float(w) - 0.5, sy = qy * Float(h) - 0.5
                            let r = FlowLight.sample(red, sx, sy), b = FlowLight.sample(blue, sx, sy)
                            let m = (r + b) / 2
                            let k = min(1, max(0, 1 - 0.6001 * (r + b)))
                            let tx = (qx + bendX[x] * (r - m) * k) * Float(w) - 0.5
                            let ty = (qy + by * (b - m) * k) * Float(h) - 0.5
                            let v = min(1, max(0, FlowLight.sample(red, tx, ty))) * 511
                            let i = y * w + x
                            amount[i] = v
                            through[i] = colours[Int(v + 0.5)]
                        }
                    }
                }
            }
        }
    }

    private func background(_ table: FlowTable) {
        let w = FlowLight.dw, h = FlowLight.dh
        out.withUnsafeMutableBufferPointer { out in
            amount.withUnsafeBufferPointer { amount in
                table.packed.withUnsafeBufferPointer { packed in
                    for y in 0..<Self.height {
                        let near = y / 2, other = min(h - 1, max(0, y % 2 == 0 ? near - 1 : near + 1))
                        let a = near * w, b = other * w, o = y * Self.width
                        for x in 0..<w {
                            let left = max(0, x - 1), right = min(w - 1, x + 1)
                            let c = 0.75 * amount[a + x] + 0.25 * amount[b + x]
                            let l = 0.75 * amount[a + left] + 0.25 * amount[b + left]
                            let r = 0.75 * amount[a + right] + 0.25 * amount[b + right]
                            out[o + 2 * x] = packed[Int(0.75 * c + 0.25 * l + 0.5)]
                            out[o + 2 * x + 1] = packed[Int(0.75 * c + 0.25 * r + 0.5)]
                        }
                    }
                }
            }
        }
    }

    private func digits(_ table: FlowTable) {
        let w = FlowLight.dw, h = FlowLight.dh
        let white = SIMD4<Float>(repeating: 255), zero = SIMD4<Float>(repeating: 0)
        let maxX = Float(w - 1), maxY = Float(h - 1)
        out.withUnsafeMutableBufferPointer { out in
            through.withUnsafeBufferPointer { through in
                for n in 0..<glass.index.count {
                    var sum = zero, covered: Float = 0
                    for k in Int(glass.first[n])..<Int(glass.first[n + 1]) {
                        let fx = min(maxX, max(0, glass.x[k])), fy = min(maxY, max(0, glass.y[k]))
                        let ix = min(w - 2, Int(fx)), iy = min(h - 2, Int(fy))
                        let tx = fx - Float(ix), ty = fy - Float(iy)
                        let j = iy * w + ix
                        let a = through[j] + (through[j + 1] - through[j]) * tx
                        let b = through[j + w] + (through[j + w + 1] - through[j + w]) * tx
                        var c = (a + (b - a) * ty).clamped(lowerBound: zero, upperBound: white)
                        c += (white - c) * glass.rim[k]
                        sum += c * glass.cover[k]
                        covered += glass.cover[k]
                    }
                    let i = Int(glass.index[n])
                    if covered < 0.999 {
                        let under = out[i]
                        let q = SIMD4<Float>(Float(under & 255), Float((under >> 8) & 255), Float((under >> 16) & 255), 0)
                        sum += q * (1 - covered)
                    }
                    out[i] = Self.pack(sum)
                }
            }
        }
    }

    /// red, green, blue, unused: one byte each
    var bytes: Data { out.withUnsafeBufferPointer { Data(buffer: $0) } }

    func image() -> CGImage? {
        guard let provider = CGDataProvider(data: bytes as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
