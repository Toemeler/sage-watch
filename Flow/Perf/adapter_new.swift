import Foundation

// the sources since the faster drawing; with LIGHT_MODE those that have the light mode

func picture(_ r: FlowRenderer) -> Data { r.bytes }

func stages(_ name: String, _ light: FlowLight, _ r: FlowRenderer) {
    time("  \(name): background") { r.background(light, part: 1) }
    time("  \(name): softer backgrounds for the glass") { r.levels() }
    time("  \(name): glass digits") { r.digits(ink: 1) }
}

func lightMode(_ light: FlowLight, _ r: FlowRenderer, _ field: FlowField, _ look: FlowLook) {
    #if LIGHT_MODE
    // open, the lamp is on, nothing moves but the light of the face
    var m = LightMotion(colour: [1, 0.72, 0.42], dots: [[1, 0.72, 0.42], [1, 1, 1], [0.45, 0.65, 1], [1, 0.35, 0.3]])
    m.open.set(1)
    m.seen.set(1)
    m.known.set(1)
    m.knob.set(1)
    m.lit.set(1)
    m.level.set(0.7)
    m.shine.set(0.7)
    for i in m.dots.indices { m.dots[i].seen.set(1) }
    time("LIGHT MODE open, whole frame") {
        light.step()
        r.draw(light: light, field: field, look: look, setup: FlowGlass.Setup(), dimmed: 0, lamp: m.picture(at: 1, shown: 1))
        _ = r.image()
    }
    var k = 0.0
    time("light mode on its way, glass new every frame", blocks: 6, each: 10) {
        k += 0.001
        m.open.set(0.5 + k)
        light.step()
        r.draw(light: light, field: field, look: look, setup: FlowGlass.Setup(), dimmed: 0, lamp: m.picture(at: 1, shown: 1))
        _ = r.image()
    }
    #endif
}
