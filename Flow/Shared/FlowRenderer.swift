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
    /// blue, green, red, unused: one byte each
    let packed: [UInt32]

    init(look: FlowLook, dimmed: Float) {
        let a = FlowColor.all[look.color], b = FlowColor.all[look.nextColor]
        func ramp(_ c: FlowColor) -> FlowRamp { FlowRamp(c.active).mixed(with: FlowRamp(c.dimmed), dimmed) }
        let mixed = look.color == look.nextColor || look.colorBlend <= 0 ? ramp(a) : ramp(a).mixed(with: ramp(b), look.colorBlend)
        packed = mixed.values.map { v in
            FlowRenderer.pack(SIMD4(FlowRamp.display(v.z), FlowRamp.display(v.y), FlowRamp.display(v.x), 0) * 255)
        }
    }
}

/// Memory for one finished picture. It is used again only after the screen has let go of it.
private final class FlowPage: @unchecked Sendable {
    static let size = FlowField.width * FlowField.height * 4
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
    private let lock = NSLock()
    private var users = 0

    deinit { bytes.deallocate() }

    var pixels: UnsafeMutablePointer<UInt32> { bytes.assumingMemoryBound(to: UInt32.self) }

    var free: Bool {
        lock.lock()
        defer { lock.unlock() }
        return users == 0
    }

    private func count(_ change: Int) {
        lock.lock()
        users += change
        lock.unlock()
    }

    /// the picture without a copy; the page counts as used until the provider is gone
    func provider() -> CGDataProvider? {
        count(1)
        let me = Unmanaged.passRetained(self)
        let made = CGDataProvider(dataInfo: me.toOpaque(), data: bytes, size: Self.size) { info, _, _ in
            guard let info else { return }
            Unmanaged<FlowPage>.fromOpaque(info).takeRetainedValue().count(-1)
        }
        if made == nil {
            me.release()
            count(-1)
        }
        return made
    }
}

/// Puts light, glass and colours together into one 324 x 394 picture. The arithmetic is in FlowCore.c.
final class FlowRenderer {
    static let width = FlowField.width, height = FlowField.height
    /// The glass has two versions that give the same picture (`testQuickPicture`): FlowGlass.swift, easy to read and to
    /// change, and FlowCore.c, about ten times faster. `false` draws with the first one.
    static var quick = true
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private let painter = flow_painter_make()
    private var glassField: FlowField?
    private var glassSetup: FlowGlass.Setup?
    private var tableLook: FlowLook?
    private var tableDimmed: Float = -1
    private var pages = [FlowPage()]
    private var page: FlowPage

    init() { page = pages[0] }
    deinit { flow_painter_free(painter) }

    @inline(__always) static func pack(_ c: SIMD4<Float>) -> UInt32 {
        let q = c.clamped(lowerBound: SIMD4(repeating: 0), upperBound: SIMD4(repeating: 255)) + 0.5
        return UInt32(q.x) | UInt32(q.y) << 8 | UInt32(q.z) << 16 | 0xFF00_0000
    }

    /// `dimmed`: 0 awake, 1 always-on. `lamp`: the light mode, while it is there
    func draw(light: FlowLight, field: FlowField, look: FlowLook, setup: FlowGlass.Setup, dimmed: Float, lamp: LightPicture? = nil) {
        var colours = look
        colours.style = .one
        colours.nextStyle = .one
        colours.styleBlend = 0
        colours.cover = 0
        if tableLook != colours || tableDimmed != dimmed {
            flow_painter_colours(painter, FlowTable(look: look, dimmed: dimmed).packed)
            tableLook = colours
            tableDimmed = dimmed
        }
        turnPage()
        background(light, part: (1 - look.cover) * (1 - dimmed))
        guard Self.quick || lamp != nil else { return model(field, setup, ink: look.ink) }
        var shape = setup
        if var lamp {
            flow_painter_glow(painter, &lamp.look, page.pixels)
            shape.shrink(lamp.open, corner: field.corner)
        }
        if glassField !== field || glassSetup != shape {
            glass(field, shape)
            glassField = field
            glassSetup = shape
        }
        levels()
        if shape.small < 1 { flow_painter_shade(painter, shape.haze, shape.small, page.pixels) }
        digits(ink: look.ink)
        if var lamp { flow_painter_switch(painter, &lamp.look, lamp.dots, Int32(lamp.dots.count), page.pixels) }
    }

    private func turnPage() {
        if !page.free {
            if let next = pages.first(where: \.free) {
                page = next
            } else {
                page = FlowPage()
                pages.append(page)
            }
        }
        // normally three are enough; after a hold-up the others give their memory back (0.5 MB each)
        if pages.count > 4 { pages.removeAll { $0 !== page && $0.free } }
    }

    var pageCount: Int { pages.count }

    /// what is behind the digits: off or always-on makes it dark, but the glass still sees the full light
    func background(_ light: FlowLight, part: Float) { flow_painter_background(painter, light.colour, part, page.pixels) }

    func glass(_ field: FlowField, _ setup: FlowGlass.Setup) {
        let digits = FlowDigits(upper: setup.rows.x, lower: setup.rows.y, upper_middle: FlowLayout.rowCentres.0 * 2,
                                lower_middle: FlowLayout.rowCentres.1 * 2, single: field.single ? 1 : 0, rim: setup.rim,
                                lens: field.style.lens * setup.small, depth: FlowGlass.lensDepth * setup.small, spread: FlowGlass.spread,
                                small: setup.small, from_x: setup.from.x, from_y: setup.from.y, to_x: setup.to.x, to_y: setup.to.y, haze: setup.haze)
        flow_painter_glass(painter, field.d, field.nx, field.ny, digits)
    }

    func levels() { flow_painter_levels(painter) }
    func digits(ink: Float) { flow_painter_digits(painter, ink, page.pixels) }

    /// the glass as FlowGlass.swift draws it
    private func model(_ field: FlowField, _ setup: FlowGlass.Setup, ink: Float) {
        var glass = FlowGlass()
        glass.build(field, setup)
        let levels = FlowLevels(), n = Self.width * Self.height
        let seen = Self.turned(flow_painter_seen(painter), n)
        var out = Self.turned(page.pixels, n)
        levels.build(seen)
        glass.paint(over: &out, picture: seen, levels: levels, ink: ink)
        page.pixels.update(from: Self.turned(out, n), count: n)
    }

    /// red and blue change places
    private static func turned(_ q: UnsafePointer<UInt32>, _ n: Int) -> [UInt32] {
        (0..<n).map { q[$0] & 0xFF00_FF00 | (q[$0] & 0xFF) << 16 | (q[$0] >> 16) & 0xFF }
    }

    /// red, green, blue, unused: one byte each
    var bytes: Data { Self.turned(page.pixels, Self.width * Self.height).withUnsafeBufferPointer { Data(buffer: $0) } }

    func image() -> CGImage? {
        guard let provider = page.provider() else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.width * 4,
                       space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
