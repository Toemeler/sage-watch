import Foundation

typealias FlowStops = [(Float, UInt32)]

/// A colour of the face: a gradient over the amount of light (0 = none, 1 = full), sRGB.
struct FlowColor: Identifiable, Equatable {
    let id: String
    let name: String
    let active: FlowStops
    /// always-on
    let dimmed: FlowStops
    /// the round swatch in the colour list, top to bottom
    let swatch: FlowStops

    init(_ id: String, _ name: String, active: FlowStops, dimmed: FlowStops, swatch: FlowStops) {
        self.id = id
        self.name = name
        self.active = active
        self.dimmed = dimmed
        self.swatch = swatch
    }

    static func == (a: FlowColor, b: FlowColor) -> Bool { a.id == b.id }

    static let all: [FlowColor] = own + newestSeason
    static let standard = "jetblack"

    static func index(of id: String) -> Int {
        all.firstIndex { $0.id == id } ?? all.firstIndex { $0.id == standard } ?? 0
    }

    private static func season(_ id: String, _ name: String, dark: UInt32, light: UInt32, main: UInt32) -> FlowColor {
        FlowColor("season." + id, name,
                  active: [(0, dark), (0.6, light), (1, main)],
                  dimmed: [(0, 0), (0.2, 0), (0.6, light), (1, main)],
                  swatch: [(0, dark), (0.7, dark), (0.75, light), (0.8, main), (1, main)])
    }

    private static let own: [FlowColor] = [
        FlowColor("natural", "Grau",
                  active: [(0, 0x000000), (0.2, 0x000000), (0.8, 0x7BD5FF), (1, 0x9EA4B5)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.8, 0x7BD5FF), (1, 0x000000)],
                  swatch: [(0, 0x989898), (0.4, 0x9BBBC7), (0.41, 0x7BD5FF), (0.7, 0x141414), (1, 0x141414)]),
        FlowColor("silver", "Silber",
                  active: [(0, 0x000000), (0.2, 0x000000), (0.8, 0xDBFF8C), (1, 0xC7C7C7)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.8, 0xDBFF8C), (1, 0x000000)],
                  swatch: [(0, 0x919191), (0.4, 0x9EAC8F), (0.41, 0xDBFF8C), (0.7, 0x141414), (1, 0x141414)]),
        FlowColor("rosegold", "Roségold",
                  active: [(0, 0x000000), (0.2, 0x000000), (0.8, 0xFD7CFF), (1, 0xD9AB90)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.8, 0xFD7CFF), (1, 0x000000)],
                  swatch: [(0, 0xAA946C), (0.4, 0xBB9197), (0.41, 0xFD7CFF), (0.7, 0x141414), (1, 0x141414)]),
        FlowColor("jetblack", "Diamantschwarz",
                  active: [(0, 0x000000), (0.2, 0x000000), (0.8, 0xBFBFBF), (1, 0x181818)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.8, 0xBFBFBF), (1, 0x000000)],
                  swatch: [(0, 0x383838), (0.4, 0x727272), (0.41, 0xBFBFBF), (0.7, 0x141414), (1, 0x141414)]),
        FlowColor("hero01", "I",
                  active: [(0, 0xD3B0F2), (0.2, 0xE677E6), (0.6, 0xFF00FF), (0.8, 0x78AAFF), (1, 0x4242C3)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.6, 0xFF00FF), (0.8, 0x78AAFF), (1, 0x4242C3)],
                  swatch: [(0, 0x4242C3), (0.1, 0x4242C3), (0.45, 0x78AAFF), (0.55, 0xDB6AE1), (0.7, 0xE677E6), (1, 0xD3B0F2)]),
        FlowColor("hero02", "II",
                  active: [(0, 0xB1F2E7), (0.2, 0x7DEAD8), (0.6, 0x9583FF), (0.8, 0x99E4FF), (1, 0x33CAFF)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.6, 0x9583FF), (0.8, 0x99E4FF), (1, 0x33CAFF)],
                  swatch: [(0, 0x33CAFF), (0.1, 0x33CAFF), (0.2, 0x99E4FF), (0.44, 0x9583FF), (0.57, 0x7DEAD8), (0.64, 0x7DEAD8), (1, 0xB1F2E7)]),
        FlowColor("hero03", "III",
                  active: [(0, 0xF2E0D2), (0.2, 0xE8C2A0), (0.6, 0xFF93CB), (0.8, 0xFF8AEE), (1, 0xFF5B57)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.6, 0xFF93CB), (0.8, 0xFF8AEE), (1, 0xFF5B57)],
                  swatch: [(0, 0xFF5B57), (0.36, 0xFF8AEE), (0.43, 0xFF8AEE), (0.5, 0xFF93CB), (0.8, 0xE8C2A0), (1, 0xF2E0D2)]),
        FlowColor("hero04", "IV",
                  active: [(0, 0xEEF2B1), (0.2, 0xF4FF68), (0.6, 0x46D865), (0.8, 0xCCF3FF), (1, 0x8CE4FF)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.6, 0x46D865), (0.8, 0xCCF3FF), (1, 0x8CE4FF)],
                  swatch: [(0, 0x8CE4FF), (0.1, 0x8CE4FF), (0.2, 0xCCF3FF), (0.44, 0x46D865), (0.57, 0xF4FF68), (0.64, 0xF4FF68), (1, 0xEEF2B1)]),
        FlowColor("hero05", "V",
                  active: [(0, 0xF7DFF6), (0.2544, 0xF7ADF5), (0.5189, 0xFF8962), (0.7859, 0xFF7143), (1, 0xEDFF73)],
                  dimmed: [(0, 0x000000), (0.2, 0x000000), (0.5189, 0xFF8962), (0.7859, 0xFF7143), (1, 0xEDFF73)],
                  swatch: [(0, 0xEDFF73), (0.08, 0xEDFF73), (0.2, 0xFF7143), (0.28, 0xFF8962), (0.5, 0xF7ADF5), (1, 0xF7DFF6)]),
    ]

    private static let newestSeason: [FlowColor] = [
        season("olive", "Oliv", dark: 0x56462B, light: 0xCCAE7D, main: 0x8B7549),
        season("burgundy", "Burgunder", dark: 0x4F2129, light: 0xD37D8C, main: 0x87414A),
        season("sand", "Sand", dark: 0xA59689, light: 0xFFF4E9, main: 0xFFE3C3),
        season("magenta", "Magenta", dark: 0x59294E, light: 0xE88ECF, main: 0xBA3890),
        season("paleSucculent", "Zartes Agavengrün", dark: 0xA59572, light: 0xFFF4D7, main: 0xFFE7A5),
        season("wildflowerBlue", "Hyazinthenblau", dark: 0x55657C, light: 0xD7E7FF, main: 0x99BCF8),
        season("navyBlue", "Navyblau", dark: 0x353F44, light: 0xC5D1D8, main: 0x727E86),
        season("lightUmber", "Hellumbra", dark: 0x6B5845, light: 0xE5C09C, main: 0xB77E3E),
        season("chambrayBlue", "Chambrayblau", dark: 0x4D515B, light: 0xD8DBE5, main: 0xA2A6B5),
        season("limestone", "Kalkstein", dark: 0x938A82, light: 0xFFEDDC, main: 0xFFD7A9),
        season("camel", "Kamelbraun", dark: 0x846544, light: 0xF4DABE, main: 0xD4A15F),
        season("sage", "Salbei", dark: 0x635D40, light: 0xEFE5AF, main: 0xB2A76A),
        season("mulberry", "Mulberry", dark: 0x442833, light: 0xD388A6, main: 0x87415A),
    ]
}

/// The gradient as 512 steps of linear light.
struct FlowRamp {
    static let steps = 512
    var values: [SIMD3<Float>]

    init(_ stops: FlowStops) {
        let positions = stops.map { $0.0 }
        let colours: [SIMD3<Float>] = stops.map { stop in
            let c = Self.rgb(stop.1)
            // a little darker, by its own brightness
            let less: Float = 0.043 * c.x + 0.143 * c.y + 0.014 * c.z
            return SIMD3(Self.linear(c.x - less), Self.linear(c.y - less), Self.linear(c.z - less))
        }
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(Self.steps)
        var k = 0
        for i in 0..<Self.steps {
            let q = Float(i) / Float(Self.steps - 1)
            while k < positions.count - 2 && q > positions[k + 1] { k += 1 }
            let span = max(positions[k + 1] - positions[k], 1e-6)
            let t = min(1, max(0, (q - positions[k]) / span))
            out.append(colours[k] + (colours[k + 1] - colours[k]) * t)
        }
        values = out
    }

    private init(values: [SIMD3<Float>]) { self.values = values }

    func mixed(with other: FlowRamp, _ t: Float) -> FlowRamp {
        if t <= 0 { return self }
        if t >= 1 { return other }
        return FlowRamp(values: zip(values, other.values).map { $0 + ($1 - $0) * t })
    }

    static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }

    static func linear(_ value: Float) -> Float {
        let c = min(1, max(0, value))
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func display(_ value: Float) -> Float {
        let c = min(1, max(0, value))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
}
