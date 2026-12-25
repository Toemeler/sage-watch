import Foundation

// the sources of this commit

func picture(_ r: FlowRenderer) -> Data { r.bytes }

func stages(_ name: String, _ light: FlowLight, _ r: FlowRenderer) {
    time("  \(name): background") { r.background(light, part: 1) }
    time("  \(name): softer backgrounds for the glass") { r.levels() }
    time("  \(name): glass digits") { r.digits(ink: 1) }
}
