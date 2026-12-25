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

/// The colours of a look for 512 amounts of light.
private struct FlowTable {
    /// ready pixels: blue, green, red, unused
    var back: [UInt32] = []
    /// the same light seen through the glass: blue, green, red, unused (0...255, can be more)
    var glass: [SIMD4<Float>] = []

    init(look: FlowLook, dimmed: Float) {
        let a = FlowColor.all[look.color], b = FlowColor.all[look.nextColor]
        func ramp(_ c: FlowColor) -> FlowRamp { FlowRamp(c.active).mixed(with: FlowRamp(c.dimmed), dimmed) }
        let mixed = look.color == look.nextColor || look.colorBlend <= 0 ? ramp(a) : ramp(a).mixed(with: ramp(b), look.colorBlend)
        let shown = (1 - look.cover) * (1 - dimmed)
        back.reserveCapacity(FlowRamp.steps)
        glass.reserveCapacity(FlowRamp.steps)
        for v in mixed.values {
            let c = SIMD3(FlowRamp.display(v.x), FlowRamp.display(v.y), FlowRamp.display(v.z))
            let y: Float = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
            // the glass lifts dark light to 0.1, stretches bright light to 1.2 and makes colours stronger
            let base: Float = 0.1 + 1.1 * y
            let g = (c - y) * 1.2 + base
            glass.append(SIMD4(g.z, g.y, g.x, 0) * 255)
            let q = c * (255 * shown) + 0.5
            back.append(UInt32(min(255, q.z)) | UInt32(min(255, q.y)) << 8 | UInt32(min(255, q.x)) << 16 | 0xFF00_0000)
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
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private let painter = flow_painter_make()
    private var glass = FlowGlass()
    private var glassField: FlowField?
    private var glassSetup: FlowGlass.Setup?
    private var tableLook: FlowLook?
    private var tableDimmed: Float = -1
    private var pages = [FlowPage()]
    private var page: FlowPage

    init() { page = pages[0] }
    deinit { flow_painter_free(painter) }

    /// `dimmed`: 0 awake, 1 always-on
    func draw(light: FlowLight, field: FlowField, look: FlowLook, setup: FlowGlass.Setup, dimmed: Float) {
        if glassField !== field || glassSetup != setup {
            glass.build(field, setup)
            flow_painter_glass(painter, Int32(glass.index.count), glass.index, glass.first, glass.x, glass.y, glass.cover, glass.rim)
            glassField = field
            glassSetup = setup
        }
        var colours = look
        colours.style = .one
        colours.nextStyle = .one
        colours.styleBlend = 0
        if tableLook != colours || tableDimmed != dimmed {
            let table = FlowTable(look: look, dimmed: dimmed)
            table.glass.withUnsafeBytes { flow_painter_colours(painter, table.back, $0.bindMemory(to: Float.self).baseAddress!) }
            tableLook = colours
            tableDimmed = dimmed
        }
        turnPage()
        background(light)
        digits()
    }

    private func turnPage() {
        if page.free { return }
        if let next = pages.first(where: \.free) {
            page = next
        } else {
            page = FlowPage()
            pages.append(page)
        }
    }

    func background(_ light: FlowLight) { flow_painter_background(painter, light.colour, page.pixels) }
    func digits() { flow_painter_digits(painter, page.pixels) }

    /// blue, green, red, unused: one byte each
    var bytes: Data { Data(bytes: page.bytes, count: FlowPage.size) }

    func image() -> CGImage? {
        guard let provider = page.provider() else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.width * 4,
                       space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
