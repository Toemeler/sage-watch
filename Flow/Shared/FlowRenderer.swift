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

    /// the digits change over halfway, where the glass is not visible
    var shownStyle: FlowStyle { styleBlend < 0.5 ? style : nextStyle }
    /// how solid the glass is: the old style fades out, the new one fades in
    var ink: Float {
        if style == nextStyle { return 1 }
        let p = Double(min(1, max(0, styleBlend)))
        return Float(p < 0.5 ? FlowCurve.bezier(0.42, 0, 1, 1, at: 1 - 2 * p) : FlowCurve.bezier(0, 0, 0.58, 1, at: 2 * p - 1))
    }
}

/// The colours of a look, ready to use: one pixel for each of 512 amounts of light.
private struct FlowTable {
    var packed: [UInt32] = []

    init(look: FlowLook, dimmed: Float) {
        let a = FlowColor.all[look.color], b = FlowColor.all[look.nextColor]
        func ramp(_ c: FlowColor) -> FlowRamp { FlowRamp(c.active).mixed(with: FlowRamp(c.dimmed), dimmed) }
        let mixed = look.color == look.nextColor || look.colorBlend <= 0 ? ramp(a) : ramp(a).mixed(with: ramp(b), look.colorBlend)
        packed = mixed.values.map { v in
            FlowRenderer.pack(SIMD4(FlowRamp.display(v.x), FlowRamp.display(v.y), FlowRamp.display(v.z), 0) * 255)
        }
    }
}

/// Puts light, glass and colours together into one 324 x 394 picture.
final class FlowRenderer {
    static let width = FlowField.width, height = FlowField.height

    private var amount = [Float](repeating: 0, count: FlowLight.dw * FlowLight.dh)
    /// the background with full light: this is what the glass sees, also while the background itself is dark
    private var picture = [UInt32](repeating: 0, count: FlowField.width * FlowField.height)
    private let levels = FlowLevels()
    private var out = [UInt32](repeating: 0, count: FlowField.width * FlowField.height)
    private var glass = FlowGlass()
    private var glassField: FlowField?
    private var glassSetup: FlowGlass.Setup?
    private var table: FlowTable?
    private var tableLook: FlowLook?
    private var tableDimmed: Float = -1
    /// 1 where the colour fringe moves the light noticeably: there every pixel is calculated by itself
    private var bent = [UInt8](repeating: 0, count: FlowLight.dw * FlowLight.dh)

    /// where a row or column of pixels looks, and how strongly it is bent
    private final class Axis {
        let at: UnsafeMutablePointer<Float>, bend: UnsafeMutablePointer<Float>
        init(_ places: [Float], size: Int) {
            at = .allocate(capacity: places.count)
            bend = .allocate(capacity: places.count)
            for (i, place) in places.enumerated() {
                let q = (place + 4) / Float(size + 8)
                at[i] = q
                bend[i] = 5 * max(0, 1 - abs(2 * q - 1)).squareRoot()
            }
        }
        deinit {
            at.deallocate()
            bend.deallocate()
        }
    }
    private let halfX = Axis((0..<FlowLight.dw).map { Float(2 * $0 + 1) }, size: FlowField.width)
    private let halfY = Axis((0..<FlowLight.dh).map { Float(2 * $0 + 1) }, size: FlowField.height)
    private let fullX = Axis((0..<FlowField.width).map { Float($0) + 0.5 }, size: FlowField.width)
    private let fullY = Axis((0..<FlowField.height).map { Float($0) + 0.5 }, size: FlowField.height)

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
        colours.cover = 0
        if table == nil || tableLook != colours || tableDimmed != dimmed {
            table = FlowTable(look: look, dimmed: dimmed)
            tableLook = colours
            tableDimmed = dimmed
        }
        guard let table else { return }
        spread(light)
        background(light, table)
        show((1 - look.cover) * (1 - dimmed))
        picture.withUnsafeBufferPointer { picture in
            levels.build(picture.baseAddress!)
            out.withUnsafeMutableBufferPointer { out in
                glass.paint(over: out.baseAddress!, picture: picture.baseAddress!, levels: levels, ink: look.ink)
            }
        }
    }

    /// the background as it appears around the digits: off or always-on makes it dark
    private func show(_ part: Float) {
        if part >= 1 {
            out.withUnsafeMutableBufferPointer { out in
                picture.withUnsafeBufferPointer { out.baseAddress!.update(from: $0.baseAddress!, count: $0.count) }
            }
            return
        }
        let k = UInt32(max(0, part) * 256 + 0.5)
        out.withUnsafeMutableBufferPointer { out in
            picture.withUnsafeBufferPointer { picture in
                for i in 0..<picture.count {
                    let p = picture[i]
                    let rb = (((p & 0x00FF_00FF) * k + 0x0080_0080) >> 8) & 0x00FF_00FF
                    let g = (((p >> 8) & 0xFF) * k + 0x80) & 0xFF00
                    out[i] = rb | g | 0xFF00_0000
                }
            }
        }
    }

    /// amount of light at one place (0...511) with the soft colour fringe, and how far the fringe moved it (pixels)
    @inline(__always) private static func shine(_ red: UnsafeMutablePointer<Float>, _ blue: UnsafeMutablePointer<Float>,
                                                _ qx: Float, _ bx: Float, _ qy: Float, _ by: Float) -> (Float, Float) {
        let w = Float(FlowLight.dw), h = Float(FlowLight.dh)
        let sx = qx * w - 0.5, sy = qy * h - 0.5
        let r = FlowLight.sample(red, sx, sy), b = FlowLight.sample(blue, sx, sy)
        let k = 1 - 0.6001 * (r + b)
        // full light: nothing moves any more
        if k <= 0 { return (min(1, max(0, r)) * 511, 0) }
        let half = (r - b) / 2 * min(1, k)
        let mx = bx * half * w, my = -by * half * h
        let v = FlowLight.sample(red, sx + mx, sy + my)
        return (min(1, max(0, v)) * 511, max(abs(mx), abs(my)))
    }

    /// the light in half size
    private func spread(_ light: FlowLight) {
        let w = FlowLight.dw, h = FlowLight.dh
        let red = light.red, blue = light.blue
        let ax = halfX.at, bx = halfX.bend, ay = halfY.at, bendY = halfY.bend
        amount.withUnsafeMutableBufferPointer { amount in
            bent.withUnsafeMutableBufferPointer { bent in
                for y in 0..<h {
                    let qy = ay[y], by = bendY[y]
                    for x in 0..<w {
                        let (v, moved) = Self.shine(red, blue, ax[x], bx[x], qy, by)
                        amount[y * w + x] = v
                        bent[y * w + x] = moved > 0.25 ? 1 : 0
                    }
                }
            }
        }
    }

    /// the light in full size
    private func background(_ light: FlowLight, _ table: FlowTable) {
        picture.withUnsafeMutableBufferPointer { out in
            amount.withUnsafeBufferPointer { amount in
                bent.withUnsafeBufferPointer { bent in
                    table.packed.withUnsafeBufferPointer { packed in
                        fill(out.baseAddress!, light, amount.baseAddress!, bent.baseAddress!, packed.baseAddress!)
                    }
                }
            }
        }
    }

    private func fill(_ out: UnsafeMutablePointer<UInt32>, _ light: FlowLight, _ amount: UnsafePointer<Float>,
                      _ bent: UnsafePointer<UInt8>, _ packed: UnsafePointer<UInt32>) {
        let w = FlowLight.dw, h = FlowLight.dh, wide = Self.width
        let red = light.red, blue = light.blue
        let ax = fullX.at, bx = fullX.bend, ay = fullY.at, bendY = fullY.bend
        for y in 0..<h {
            let up = max(0, y - 1) * w, here = y * w, down = min(h - 1, y + 1) * w
            for x in 0..<w {
                let left = max(0, x - 1), right = min(w - 1, x + 1)
                let o = 2 * y * wide + 2 * x
                let beside: UInt8 = bent[here + left] | bent[here + right]
                let near: UInt8 = bent[here + x] | beside | bent[up + x] | bent[down + x]
                if near != 0 {
                    for n in 0..<2 {
                        let qy = ay[2 * y + n], by = bendY[2 * y + n]
                        for m in 0..<2 {
                            let v = Self.shine(red, blue, ax[2 * x + m], bx[2 * x + m], qy, by).0
                            out[o + n * wide + m] = packed[Int(v + 0.5)]
                        }
                    }
                    continue
                }
                let c = amount[here + x]
                for n in 0..<2 {
                    let next = n == 0 ? up : down
                    let q = 0.75 * c + 0.25 * amount[next + x]
                    let l = 0.75 * amount[here + left] + 0.25 * amount[next + left]
                    let r = 0.75 * amount[here + right] + 0.25 * amount[next + right]
                    out[o + n * wide] = packed[Int(0.75 * q + 0.25 * l + 0.5)]
                    out[o + n * wide + 1] = packed[Int(0.75 * q + 0.25 * r + 0.5)]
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
