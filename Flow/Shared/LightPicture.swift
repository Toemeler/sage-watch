import Foundation

/// The light mode at one moment, in the numbers the drawing needs.
struct LightPicture {
    /// 0 = the plain face, 1 = the time is small
    var open: Float
    var look: FlowSwitch
    var dots: [FlowDot]
}

extension LightMotion {
    /// `shown`: brightness of the background, 1 = awake
    func picture(at t: Double, shown: Float) -> LightPicture {
        typealias L = LightDesign
        func unit(_ v: Double) -> Double { min(1, max(0, v)) }
        func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> FlowBar { FlowBar(x: Float(x), y: Float(y), w: Float(w), h: Float(h)) }
        func tint(_ c: [Double]) -> FlowTint { FlowTint(red: Float(c[0]), green: Float(c[1]), blue: Float(c[2])) }

        let there = unit(seen.at(t)), size = L.small + (1 - L.small) * there
        let cx = L.switch[0], cy = L.switch[1], width = L.switch[2], height = L.switch[3]
        let drop = 1 - unit(known.at(t)), grow = drop > 0 ? 1 : 1 + (L.swell - 1) * grown(at: t)
        let x = (2 * knob.at(t) - 1) * LightPlaces.way * (1 - drop), wide = L.knob[0] + 2 * LightPlaces.way * drop
        let bright = level.at(t), glow = L.glow[0] + (1 - L.glow[0]) * pow(max(0, bright), L.glow[1])
        let around = there * L.halo * pow(max(0, shine.at(t)), L.glow[1])

        var s = FlowSwitch()
        s.shown = shown
        s.seen = Float(there)
        s.lit = Float(unit(lit.at(t)))
        s.milky = Float(milky(at: t))
        s.body = bar(2 * cx, 2 * cy, width * size, height * size)
        s.knob = bar(2 * (cx + x * size), 2 * cy, wide * size * grow, L.knob[1] * size * grow)
        s.fill = tint(colour.map { $0.at(t) * glow })
        s.halo = tint(halo.map { $0.at(t) * around })
        s.bar = Float(unit(self.bar.at(t)))
        s.level = Float(unit((bright - L.darkest) / (1 - L.darkest)))

        s.lens = FlowStyle.one.lens
        s.depth = FlowGlass.lensDepth
        s.spread = FlowGlass.spread
        s.rim = Float(L.rim)
        s.milk = Float(L.milk)
        s.shade = Float(L.shade)
        s.reach = Float(L.haloDeep)
        s.grey = Float(L.calm[0])
        s.dark = Float(L.calm[1])
        s.core_size = Float(L.core[0])
        s.core_white = Float(L.core[1])
        s.core_part = Float(L.core[2])
        s.core_edge = Float(L.core[3])
        s.knob_rim = Float(L.knobRim[0])
        s.knob_side = Float(L.knobRim[1])
        s.knob_shade = Float(L.knobRim[2])
        s.crown = bar(2 * L.bar[0] + L.bar[2], 2 * L.bar[1] + L.bar[3], L.bar[2], L.bar[3])
        s.crown_on = tint(L.barOn)
        s.crown_off = tint(L.barOff)

        let row = LightPlaces.dots(dots.count)
        let round = zip(dots, row.x).map { dot, x -> FlowDot in
            let come = unit(dot.seen.at(t)), radius = row.size * (L.small + (1 - L.small) * come) * (1 - L.pressIn * dot.press.at(t))
            return FlowDot(x: Float(2 * x), y: Float(2 * L.dotsY), radius: Float(radius), seen: Float(come), ring: Float(unit(dot.ring.at(t))), tint: tint(dot.tint))
        }
        return LightPicture(open: Float(open.at(t)), look: s, dots: round)
    }
}

extension FlowGlass.Setup {
    /// the digits on their way to the upper right corner; `corner` is the right and the upper end of the large ones, in pixels
    mutating func shrink(_ open: Float, corner: V2) {
        guard open != 0 else { return }
        let time = LightDesign.time.map { Float($0) }
        small = 1 + (time[0] - 1) * open
        from = corner
        to = corner + (V2(2 * (162 - time[1]), 2 * time[2]) - corner) * open
        rim += (time[3] - rim) * open
        haze = time[4] * open
    }
}
