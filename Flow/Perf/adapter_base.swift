import Foundation

// the old sources (a copy whose private parts are opened by bench.sh)

func picture(_ r: FlowRenderer) -> Data { r.bytes }

func stages(_ name: String, _ light: FlowLight, _ r: FlowRenderer) {
    let table = r.table!
    time("  \(name): background") {
        r.spread(light)
        r.background(light, table)
        r.show(1)
    }
    time("  \(name): softer backgrounds for the glass") { r.picture.withUnsafeBufferPointer { r.levels.build($0.baseAddress!) } }
    time("  \(name): glass digits") {
        r.picture.withUnsafeBufferPointer { picture in
            r.out.withUnsafeMutableBufferPointer { r.glass.paint(over: $0.baseAddress!, picture: picture.baseAddress!, levels: r.levels, ink: 1) }
        }
    }
}

func lightMode(_ light: FlowLight, _ r: FlowRenderer, _ field: FlowField, _ look: FlowLook) {}
