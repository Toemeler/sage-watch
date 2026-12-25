import Foundation

// the sources of this commit

/// red, green, blue, unused, as the old version keeps its pixels
func picture(_ r: FlowRenderer) -> Data {
    var d = r.bytes
    d.withUnsafeMutableBytes { q in
        for i in stride(from: 0, to: q.count, by: 4) { q.swapAt(i, i + 2) }
    }
    return d
}

func stages(_ name: String, _ light: FlowLight, _ r: FlowRenderer) {
    time("  \(name): background and light for the glass") { r.background(light) }
    time("  \(name): glass digits") { r.digits() }
}
