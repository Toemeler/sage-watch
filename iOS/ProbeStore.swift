import Foundation
import HealthKit
import UIKit
import WatchConnectivity

/// One live value from the watch's probe.
enum ProbeValue: Equatable {
    case number(Double)
    case text(String)

    var display: String {
        switch self {
        case .number(let v):
            let a = abs(v)
            if a >= 10_000 { return String(format: "%.0f", v) }
            if a >= 100 { return String(format: "%.1f", v) }
            if a >= 1 { return String(format: "%.2f", v) }
            return String(format: "%.4f", v)
        case .text(let s):
            return s
        }
    }

    var number: Double? {
        if case .number(let v) = self { return v }
        return nil
    }
}

/// The iPhone side of the data lab: the watch probe's snapshots (once a second while the watch is near), their
/// history for charts, and a log of every snapshot on the iPhone (`Documents/ProbeLive/probe-live_<day>.jsonl`, also
/// in the Files app). The probe's files arrive separately, through `Receiver`, under Recordings/probe-….
final class ProbeStore: ObservableObject {
    static let shared = ProbeStore()

    @Published private(set) var latest: [String: ProbeValue] = [:]
    @Published private(set) var units: [String: String] = [:]
    @Published private(set) var lastSnapshot: Date?
    @Published private(set) var snapshots = 0
    @Published private(set) var wave: [Float] = []
    @Published private(set) var watchRunning: Bool?
    @Published private(set) var watchSince: Date?
    @Published var status: String?

    /// newest values per numeric key, for the charts (at most `historyLimit` each: one hour at one a second)
    private(set) var history: [String: [(Date, Double)]] = [:]
    static let historyLimit = 3600

    static var logRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ProbeLive", isDirectory: true)
    }

    private let logQueue = DispatchQueue(label: "sage.probe.log", qos: .utility)
    private var logHandle: FileHandle?
    private var logDay = ""
    @Published private(set) var logFile: URL?
    @Published private(set) var logBytes: Int64 = 0

    /// groups in the order the Lab tab shows them
    static let groupOrder = ["watch", "hk", "motion", "air", "steps", "activity", "gps", "lines", "probe"]

    static func groupTitle(_ g: String) -> String {
        switch g {
        case "watch": return "Watch"
        case "hk": return "Health (newest sample)"
        case "motion": return "Motion 50 Hz"
        case "air": return "Barometer and altitude"
        case "steps": return "Pedometer"
        case "activity": return "Activity"
        case "gps": return "Location and compass"
        case "lines": return "Lines recorded per stream"
        case "probe": return "Probe"
        default: return g
        }
    }

    /// main queue
    func receive(_ snapshot: [String: Any], wave data: Data?) {
        let now = Date()
        var next = latest
        var nextUnits = units
        for (key, raw) in snapshot {
            if key == "t" { continue }
            if key.hasPrefix("unit.") {
                if let s = raw as? String { nextUnits[String(key.dropFirst(5))] = s }
                continue
            }
            if let v = raw as? Double {
                next[key] = .number(v)
                appendHistory(key, now, v)
            } else if let v = raw as? Int {
                next[key] = .number(Double(v))
                appendHistory(key, now, Double(v))
            } else if let s = raw as? String {
                next[key] = .text(s)
            } else if let b = raw as? Bool {
                next[key] = .text(b ? "yes" : "no")
            }
        }
        latest = next
        units = nextUnits
        lastSnapshot = now
        snapshots += 1
        watchRunning = true
        if let data {
            var w = wave + ProbeLink.unpackWave(data)
            if w.count > 500 { w.removeFirst(w.count - 500) }
            wave = w
        }
        log(snapshot, at: now)
    }

    private func appendHistory(_ key: String, _ t: Date, _ v: Double) {
        var h = history[key] ?? []
        h.append((t, v))
        if h.count > Self.historyLimit { h.removeFirst(h.count - Self.historyLimit) }
        history[key] = h
    }

    /// keys of one group, sorted, without the group prefix shown twice
    func keys(in group: String) -> [String] {
        latest.keys.filter { Self.group(of: $0) == group }.sorted()
    }

    var groups: [String] {
        let present = Set(latest.keys.map { Self.group(of: $0) })
        let known = Self.groupOrder.filter { present.contains($0) }
        let other = present.subtracting(Self.groupOrder).sorted()
        return known + other
    }

    static func group(of key: String) -> String {
        guard let dot = key.firstIndex(of: ".") else { return "probe" }
        return String(key[key.startIndex..<dot])
    }

    static func label(of key: String) -> String {
        guard let dot = key.firstIndex(of: ".") else { return key }
        return String(key[key.index(after: dot)...])
    }

    // MARK: the iPhone's own log of every snapshot

    private func log(_ snapshot: [String: Any], at t: Date) {
        var clean: [String: Any] = [:]
        for (k, v) in snapshot where v is Double || v is Int || v is String || v is Bool { clean[k] = v }
        clean["received"] = t.timeIntervalSince1970
        guard let data = try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys]) else { return }
        let day = RecordingFormat.stamp(t, "yyyyMMdd")
        logQueue.async {
            if day != self.logDay || self.logHandle == nil {
                try? self.logHandle?.close()
                let fm = FileManager.default
                try? fm.createDirectory(at: Self.logRoot, withIntermediateDirectories: true)
                let url = Self.logRoot.appendingPathComponent("probe-live_\(day).jsonl")
                if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
                self.logHandle = try? FileHandle(forWritingTo: url)
                _ = try? self.logHandle?.seekToEnd()
                self.logDay = day
                DispatchQueue.main.async { self.logFile = url }
            }
            var line = data
            line.append(0x0A)
            try? self.logHandle?.write(contentsOf: line)
            if let size = try? self.logHandle?.offset() {
                DispatchQueue.main.async { self.logBytes = Int64(size) }
            }
        }
    }

    // MARK: saved history

    /// Everything saved on this iPhone for one live key: every snapshot in the live log (one a second while the
    /// watch was near) and, for a Health value, every sample in the recorded runs (also when it was not near).
    /// Blocking; call off the main thread.
    static func savedHistory(key: String) -> TimeSeries {
        var t: [Double] = []
        var v: [Double] = []
        let fm = FileManager.default
        let logs = ((try? fm.contentsOfDirectory(at: logRoot, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // the log is JSON with sorted keys; JSONSerialization writes "/" as "\/"
        let needles = ["\"" + key + "\":", "\"" + key.replacingOccurrences(of: "/", with: "\\/") + "\":"]
        let received = "\"received\":"
        for url in logs {
            autoreleasepool {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
                for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                    guard let value = Self.number(after: needles, in: line),
                          let at = Self.number(after: [received], in: line) else { continue }
                    t.append(at)
                    v.append(value)
                }
            }
        }
        if key.hasPrefix("hk.") {
            let type = String(key.dropFirst(3))
            for seg in (try? fm.contentsOfDirectory(at: Receiver.root, includingPropertiesForKeys: nil)) ?? []
            where seg.lastPathComponent.hasPrefix(ProbeFormat.segmentPrefix) {
                let d = ProbeStreamData.load(segment: seg, stream: ProbeFormat.health, maxBytes: 200_000_000)
                if let s = d.health[type] {
                    t += s.t
                    v += s.v
                }
            }
        }
        // one series, by time, without the same moment twice (the backfill repeats samples across runs)
        let order = t.indices.sorted { t[$0] < t[$1] }
        var out = TimeSeries()
        out.t.reserveCapacity(order.count)
        out.v.reserveCapacity(order.count)
        for i in order {
            if let last = out.t.last, abs(last - t[i]) < 0.001, out.v.last == v[i] { continue }
            out.t.append(t[i])
            out.v.append(v[i])
        }
        return out
    }

    /// the number right after the first of `needles` found in `line` (nil when absent or not a number)
    static func number<S: StringProtocol>(after needles: [String], in line: S) -> Double? {
        for needle in needles {
            guard let r = line.range(of: needle) else { continue }
            var end = r.upperBound
            while end < line.endIndex, line[end] != ",", line[end] != "}" { end = line.index(after: end) }
            return Double(line[r.upperBound..<end].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// every day's live log as zips of at most 30 MB each; blocking, call off the main thread
    static func zipLog() throws -> [URL] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: logRoot, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
        return try ZipExport.make(files, name: "probe-live")
    }

    // MARK: commands to the watch

    /// asks the watch for live snapshots for the next `ProbeLink.liveFor` seconds; only while this app is in front,
    /// so in the background neither the watch nor this app wakes every second (main thread)
    func pingLive() {
        let active = MainActor.assumeIsolated { UIApplication.shared.applicationState == .active }
        guard active, WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        WCSession.default.sendMessage([ProbeLink.commandKey: ProbeLink.live], replyHandler: nil, errorHandler: nil)
    }

    func send(_ command: String) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else {
            status = "The watch link is not ready."
            return
        }
        let session = WCSession.default
        guard session.isReachable else {
            status = "Watch not reachable. Open Sage on the watch (or tap Open Sage on the watch)."
            return
        }
        status = "Sending \(command)…"
        session.sendMessage([ProbeLink.commandKey: command], replyHandler: { reply in
            let running = reply[ProbeLink.runningKey] as? Bool
            let since = (reply[ProbeLink.sinceKey] as? Double).map { Date(timeIntervalSince1970: $0) }
            DispatchQueue.main.async {
                self.watchRunning = running
                self.watchSince = since
                self.status = running == true ? "Probe is running on the watch." : "Probe is off on the watch."
            }
        }, errorHandler: { error in
            DispatchQueue.main.async { self.status = "Watch: \(error.localizedDescription)" }
        })
    }

    /// opens the app on the watch, which starts the probe (its workout session keeps it running); asks for its
    /// state a few seconds later
    func startOnWatch() {
        status = "Opening Sage on the watch…"
        HKHealthStore().startWatchApp(with: WatchLaunch.configuration()) { ok, error in
            DispatchQueue.main.async {
                if !ok {
                    self.status = "Could not open Sage on the watch: \(error?.localizedDescription ?? "unknown error")"
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.send(ProbeLink.status) }
            }
        }
    }

    func clearLive() {
        latest = [:]
        history = [:]
        wave = []
        snapshots = 0
        lastSnapshot = nil
    }
}

/// One stream of a probe segment on the iPhone: its chunk files merged into number arrays (times in unix s, every
/// numeric column as Float), the newest raw lines for the table, and for the Health stream every sample by type.
struct ProbeStreamData {
    let columns: [String]
    /// unix seconds, ascending
    let times: [Double]
    /// per column (index as in `columns`), one value per time; NaN where the field is empty or not a number
    let values: [[Float]]
    /// the newest raw lines, newest last
    let newest: [String]
    let totalLines: Int
    let bytes: Int64
    let loadedBytes: Int64
    /// Health stream only: type -> (times, values) and its unit
    let health: [String: TimeSeries]
    let healthUnits: [String: String]

    /// Reads the newest `maxBytes` of the stream's chunks (50 Hz motion: about 2.5 hours per 40 MB).
    static func load(segment: URL, stream: String, maxBytes: Int64 = 40_000_000) -> ProbeStreamData {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: segment.path)) ?? [])
            .filter { RecordingFormat.stream(ofFile: $0) == stream }
            .sorted()
        var sizes: [(String, Int64)] = []
        var total: Int64 = 0
        for n in names {
            let size = ((try? fm.attributesOfItem(atPath: segment.appendingPathComponent(n).path))?[.size] as? NSNumber)?.int64Value ?? 0
            sizes.append((n, size))
            total += size
        }
        var picked: [String] = []
        var budget = maxBytes
        var loaded: Int64 = 0
        for (n, size) in sizes.reversed() {
            if !picked.isEmpty && budget - size < 0 { break }
            picked.insert(n, at: 0)
            budget -= size
            loaded += size
        }

        var columns: [String] = ProbeFormat.header(of: stream).components(separatedBy: ",")
        let isHealth = stream == ProbeFormat.health
        var rows: [(Double, [Float])] = []
        var newest: [String] = []
        var health: [String: TimeSeries] = [:]
        var units: [String: String] = [:]
        var lines = 0
        for n in picked {
            autoreleasepool {
                guard let text = try? String(contentsOf: segment.appendingPathComponent(n), encoding: .utf8) else { return }
                var first = true
                for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                    if first {
                        first = false
                        if RecordingFormat.lineTime(line) == nil {
                            columns = line.components(separatedBy: ",")
                            continue
                        }
                    }
                    let fields = line.split(separator: ",", omittingEmptySubsequences: false)
                    guard let t = fields.first.flatMap({ Double($0) }) else { continue }
                    lines += 1
                    if isHealth {
                        // unix_start,unix_end,type,value,unit,source,device
                        if fields.count >= 5, let v = Double(fields[3]) {
                            let type = String(fields[2])
                            var s = health[type] ?? TimeSeries()
                            s.t.append(t)
                            s.v.append(v)
                            health[type] = s
                            units[type] = String(fields[4])
                        }
                    } else {
                        var row = [Float](repeating: .nan, count: fields.count)
                        for k in 1..<max(1, fields.count) { row[k] = Float(fields[k]) ?? .nan }
                        rows.append((t, row))
                    }
                    if newest.count >= 40 { newest.removeFirst() }
                    newest.append(String(line))
                }
            }
        }
        // chunks can overlap after a restart, and the health backfill comes in any order: sort by time
        rows.sort { $0.0 < $1.0 }
        for (type, s) in health {
            let order = s.t.indices.sorted { s.t[$0] < s.t[$1] }
            health[type] = TimeSeries(t: order.map { s.t[$0] }, v: order.map { s.v[$0] })
        }
        var values: [[Float]] = Array(repeating: [], count: columns.count)
        for k in 0..<columns.count { values[k].reserveCapacity(rows.count) }
        for (_, row) in rows {
            for k in 0..<columns.count { values[k].append(k < row.count ? row[k] : .nan) }
        }
        return ProbeStreamData(columns: columns, times: rows.map { $0.0 }, values: values, newest: newest,
                               totalLines: lines, bytes: total, loadedBytes: loaded, health: health, healthUnits: units)
    }

    /// the numeric columns besides the time (a column counts when its newest values are numbers)
    var numericColumns: [Int] {
        guard !times.isEmpty else { return [] }
        var out: [Int] = []
        for k in 1..<max(1, columns.count) {
            let col = values[k]
            let tail = col.suffix(50)
            if tail.contains(where: { !$0.isNaN }) { out.append(k) }
        }
        return out
    }

    /// one column as a chartable series
    func series(column k: Int) -> TimeSeries {
        guard k < values.count else { return TimeSeries() }
        return TimeSeries(t: times, v: values[k].map { Double($0) })
    }

    /// the unit in a column name ("pressure_kpa" -> "kPa", "speed_mps" -> "m/s"), for the axis
    static func unit(of column: String) -> String {
        let map: [String: String] = ["kpa": "kPa", "m": "m", "mps": "m/s", "deg": "°", "g": "g", "s": "s", "mb": "MB",
                                     "ut": "µT", "acc": "m", "sps": "steps/s", "spm": "s/m"]
        guard let last = column.split(separator: "_").last, column.contains("_") else {
            if ["ax", "ay", "az", "gx", "gy", "gz", "x", "y", "z"].contains(column) { return "g" }
            if ["rx", "ry", "rz"].contains(column) { return "rad/s" }
            if ["roll", "pitch", "yaw"].contains(column) { return "rad" }
            if ["mx", "my", "mz"].contains(column) { return "µT" }
            return ""
        }
        return map[String(last)] ?? ""
    }
}
