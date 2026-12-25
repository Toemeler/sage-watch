import Foundation

// the old sources (a copy whose private parts are opened by baseline.sh)

func picture(_ r: FlowRenderer) -> Data { r.bytes }

func stages(_ name: String, _ light: FlowLight, _ r: FlowRenderer) {
    let table = r.table!
    time("  \(name): light in half size") { r.spread(light) }
    time("  \(name): background in full size") { r.background(light, table) }
    time("  \(name): glass digits") { r.digits(table) }
    time("  \(name): colour table", blocks: 6, each: 5) { _ = FlowTable(look: look("hero01"), dimmed: 0.3) }
}
