import Foundation

// Measures the picture calculation by itself, as a small Mac program. The same file is compiled against the old and
// the new sources, so both are timed the same way on the same machine. Times are processor time of this thread.
// usage: bench <folder for pictures> [file for the table of times]

func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }

struct Row { var name: String; var mean: Double; var best: Double }
var rows: [Row] = []

/// runs `work` in blocks; reports the mean and the best block (ms per call)
@discardableResult
func time(_ name: String, blocks: Int = 12, each: Int = 30, _ work: () -> Void) -> Double {
    var all: [Double] = []
    for _ in 0..<blocks {
        let t = cpu()
        for _ in 0..<each { work() }
        all.append((cpu() - t) / Double(each))
    }
    let mean = all.reduce(0, +) / Double(all.count)
    rows.append(Row(name: name, mean: mean, best: all.min()!))
    return mean
}

func look(_ color: String, _ style: FlowStyle = .one, cover: Float = 0) -> FlowLook {
    let c = FlowColor.index(of: color)
    return FlowLook(style: style, nextStyle: style, styleBlend: 0, cover: cover, color: c, nextColor: c, colorBlend: 0)
}

/// Made-up digits, rings out of curves, in the form of the app's exact outlines: those take another way than the stand-in
/// digits, and the watch only ever goes that way.
func rings() -> FlowOutlines {
    func ring(_ rx: Double, _ ry: Double, _ turn: Double) -> [[[Double]]] {
        (0..<8).map { (i: Int) -> [[Double]] in
            let a = turn * Double(i) * Double.pi / 4, b = turn * Double(i + 1) * Double.pi / 4
            let k = 4.0 / 3.0 * tan((b - a) / 4)
            let points: [[Double]] = [[cos(a), sin(a)], [cos(a) - k * sin(a), sin(a) + k * cos(a)], [cos(b) + k * sin(b), sin(b) - k * cos(b)], [cos(b), sin(b)]]
            return points.map { (p: [Double]) -> [Double] in [0.3 + rx * p[0], -0.4 + ry * p[1]] }
        }
    }
    let left: [String: Any] = ["g": "o", "x": 14], right: [String: Any] = ["g": "o", "x": 84]
    let large: [String: Any] = ["g": "o", "s": 200, "x": 20, "y": 170]
    let rows = [[[String: Any]]](repeating: [left, right], count: 60), hours = [[String: Any]](repeating: large, count: 24)
    let file: [String: Any] = ["size": 110, "base": [92, 184], "glyphs": ["o": [ring(0.29, 0.39, 1), ring(0.15, 0.25, -1)]],
                               "rows": ["1": rows, "2": rows], "hours": ["1": hours, "2": hours]]
    guard let data = try? JSONSerialization.data(withJSONObject: file), let read = FlowOutlines(data) else { fatalError("the made-up digits are not in the app's format") }
    return read
}

@main
struct Bench {
    static func main() throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // MARK: pictures for the comparison
        let fields = [FlowStyle.one: FlowField(hour: 22, minute: 36, style: .one), .two: FlowField(hour: 22, minute: 36, style: .two)]
        let hour = FlowField(hour: 10, minute: 0, style: .two)
        do {
            let light = FlowLight(), renderer = FlowRenderer()
            func shot(_ name: String, _ l: FlowLook, _ f: FlowField, dimmed: Float = 0) throws {
                let r: V2 = dimmed > 0 ? V2(1 - 0.05 * dimmed, 1 - 0.05 * dimmed) : V2(1, 1)
                renderer.draw(light: light, field: f, look: l, setup: FlowGlass.Setup(rows: r, rim: 1.5 + 0.5 * dimmed), dimmed: dimmed)
                try picture(renderer).write(to: out.appendingPathComponent(name + ".rgb"))
            }
            for step in 1...900 {
                // from second 14 on the wrist moves
                let t = Float(step) / 30
                let wrist = step > 420 ? V2(0.5 * sin(2.1 * t), 0.4 * sin(1.3 * t + 1)) : V2(0, 0)
                light.step(wrist: wrist)
                if [60, 105, 150, 195, 210, 240, 330, 420, 500, 650, 800, 900].contains(step) {
                    try shot("s\(step)-jetblack-I", look("jetblack"), fields[.one]!)
                    try shot("s\(step)-hero01-II", look("hero01", .two), fields[.two]!)
                }
                if [150, 420, 900].contains(step) {
                    try Data(bytes: light.red, count: 4 * FlowLight.dw * FlowLight.dh).write(to: out.appendingPathComponent("light-\(step).f32"))
                }
                if step == 420 {
                    for c in FlowColor.all { try shot("c-" + c.id, look(c.id), fields[.one]!) }
                    try shot("hour-hero02-II", look("hero02", .two), hour)
                    try shot("off-jetblack-I", look("jetblack", cover: 1), fields[.one]!)
                    try shot("off-hero03-II", look("hero03", .two, cover: 1), fields[.two]!)
                    try shot("half-hero04-I", look("hero04", cover: 0.5), fields[.one]!)
                    try shot("alwayson-jetblack-I", look("jetblack"), fields[.one]!, dimmed: 1)
                    try shot("alwayson-hero01-II", look("hero01", .two), fields[.two]!, dimmed: 1)
                    try shot("waking-hero05-I", look("hero05"), fields[.one]!, dimmed: 0.4)
                    var change = look("jetblack")
                    change.nextStyle = .two
                    change.styleBlend = 0.3
                    try shot("change-jetblack-I", change, fields[.one]!)
                }
            }
        }

        // the way into always-on, and standing still while the look is changed
        do {
            let light = FlowLight(), renderer = FlowRenderer()
            func shot(_ name: String) throws {
                renderer.draw(light: light, field: fields[.one]!, look: look("jetblack"), setup: FlowGlass.Setup(), dimmed: 0)
                try picture(renderer).write(to: out.appendingPathComponent(name + ".rgb"))
            }
            for _ in 0..<200 { light.step() }
            for k in 1...30 {
                let p = Float(k) / 30
                light.step(speed: 1 - p, centre: p, turn: p * 0.7)
            }
            try shot("asleep-jetblack-I")
            for _ in 0..<60 { light.step() }
            for _ in 0..<15 { light.step(speed: 0) }
            try shot("standing-jetblack-I")
        }

        guard CommandLine.arguments.count > 2 else { return }

        // MARK: time
        let light = FlowLight(), renderer = FlowRenderer()
        for _ in 0..<300 { light.step() }
        let still = FlowGlass.Setup()
        time("light: one step") { light.step() }
        for (name, l, f) in [("jetblack I", look("jetblack"), fields[.one]!), ("hero01 II", look("hero01", .two), fields[.two]!),
                             ("jetblack I, background off", look("jetblack", cover: 1), fields[.one]!)] {
            renderer.draw(light: light, field: f, look: l, setup: still, dimmed: 0)
            stages(name, light, renderer)
            // the light moves on, as it does on the watch
            time("draw \(name)") { light.step(); renderer.draw(light: light, field: f, look: l, setup: still, dimmed: 0) }
        }
        time("picture object") { _ = renderer.image() }
        var k: Float = 0
        time("draw, glass new every frame (waking up)", blocks: 6, each: 10) {
            k += 0.0001
            renderer.draw(light: light, field: fields[.one]!, look: look("jetblack"), setup: FlowGlass.Setup(rows: V2(0.96 + k, 0.97 + k), rim: 1.6), dimmed: 0.2 + k)
        }
        time("always-on picture without new shapes", blocks: 6, each: 10) {
            k += 0.0001
            renderer.draw(light: light, field: fields[.one]!, look: look("jetblack"), setup: FlowGlass.Setup(rows: V2(0.95, 0.95 + k / 10), rim: 2), dimmed: 1)
            _ = renderer.image()
        }
        var m = 0
        time("new digit shapes I", blocks: 6, each: 1) { m += 7; _ = FlowField(hour: 13, minute: m, style: .one) }
        time("new digit shapes II", blocks: 6, each: 1) { m += 1; _ = FlowField(hour: 13, minute: m, style: .two) }
        let exact = rings(), ring = FlowField(hour: 13, minute: 1, style: .one, outlines: exact)
        let inside = (0..<FlowField.width * FlowField.height).filter { ring.d[$0] < 0 }.count
        guard inside > 40_000, inside < 52_000 else { fatalError("the rings are not where they belong: \(inside) pixels inside instead of 46000") }
        time("NEW DIGITS as in the app, exact outlines", blocks: 12, each: 5) { _ = FlowField(hour: 13, minute: 1, style: .one, outlines: exact) }
        // one whole lap of the light: everything the engine does for a frame
        let l = look("jetblack")
        time("WHOLE FRAME (one 12 s lap)", blocks: 3, each: 360) {
            light.step()
            renderer.draw(light: light, field: fields[.one]!, look: l, setup: still, dimmed: 0)
            _ = renderer.image()
        }

        lightMode(light, renderer, fields[.one]!, l)

        var text = "| step | mean ms | best ms |\n|---|---|---|\n"
        for r in rows { text += "| \(r.name) | \(String(format: "%.3f", r.mean)) | \(String(format: "%.3f", r.best)) |\n" }
        print(text)
        try text.write(toFile: CommandLine.arguments[2], atomically: true, encoding: .utf8)
    }
}
