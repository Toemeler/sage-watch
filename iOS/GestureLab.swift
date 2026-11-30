import SwiftUI
import WatchConnectivity

/// The iPhone side of the gesture lab: every gesture the watch detected, and your ratings: was it you (hit) or
/// not (false trigger), what you did that it missed, and your verdict per gesture. Everything is appended to
/// `Documents/ProbeLive/gestures.jsonl` (pulled to the PC with the live log) and read back at launch.
final class GestureLab: ObservableObject {
    static let shared = GestureLab()

    struct Detection: Identifiable, Equatable {
        let kind: GestureKind
        let t: Double
        let score: Double
        /// true: you did it, false: you did not
        var mine: Bool?
        var id: String { "\(kind.rawValue)|\(Int((t * 1000).rounded()))" }
    }

    struct Tally {
        var detected = 0
        var hits = 0
        var falses = 0
        var misses = 0
    }

    @Published private(set) var detections: [Detection] = []     // newest last
    @Published private(set) var misses: [GestureKind: [Double]] = [:]
    @Published private(set) var verdicts: [GestureKind: String] = [:]

    /// one lamp switch as the watch saw it (or the test button here)
    struct LampEvent: Identifiable {
        let id = UUID()
        let t: Double
        let reason: String
        let ok: Bool
        let on: Bool
        let count: Int
        let total: Int
        let ms: Int
        let route: String
        let target: String
        let error: String?

        init(_ o: [String: Any], reason: String? = nil) {
            t = o["t"] as? Double ?? Date().timeIntervalSince1970
            self.reason = reason ?? o[LampLink.reasonKey] as? String ?? o["kind"] as? String ?? ""
            ok = o[LampLink.okKey] as? Bool ?? false
            on = o[LampLink.onKey] as? Bool ?? false
            count = o[LampLink.countKey] as? Int ?? 0
            total = o[LampLink.totalKey] as? Int ?? 0
            ms = o[LampLink.msKey] as? Int ?? 0
            route = o[LampLink.routeKey] as? String ?? "iPhone"
            target = o[LampLink.targetKey] as? String ?? o["target"] as? String ?? Lamp.all
            error = o[LampLink.errorKey] as? String
        }
    }
    @Published private(set) var lampLog: [LampEvent] = []        // newest last
    /// which gesture switches which lamp (Lamp.all or a bulb's IP); no entry: the gesture does not switch
    @Published private(set) var lampTargets: [GestureKind: String] = [:]
    var lampKinds: Set<GestureKind> { Set(lampTargets.keys) }

    static var file: URL { ProbeStore.logRoot.appendingPathComponent("gestures.jsonl") }

    private init() {
        let raw = UserDefaults.standard.dictionary(forKey: LampLink.targetsKey) as? [String: String] ?? [:]
        for (k, v) in raw { if let kind = GestureKind(rawValue: k) { lampTargets[kind] = v } }
        load()
    }

    // MARK: lamp

    /// nil: this gesture does not switch any lamp
    func setLamp(_ kind: GestureKind, target: String?) {
        lampTargets[kind] = target
        UserDefaults.standard.set(rawTargets, forKey: LampLink.targetsKey)
        append(["type": "lampTargets", "targets": rawTargets, "t": Date().timeIntervalSince1970])
        pushLamp()
    }

    private var rawTargets: [String: String] {
        var out: [String: String] = [:]
        for (k, v) in lampTargets { out[k.rawValue] = v }
        return out
    }

    /// tells the watch (application context: arrives even when the watch app runs later)
    func pushLamp() {
        importCloud()
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        var c: [String: Any] = [LampLink.targetsKey: rawTargets, LampLink.namesKey: Lamp.names]
        if let a = SmartThings.auth, let data = try? JSONEncoder().encode(a) { c[SmartThings.key] = data }
        c[WakePlan.key] = WakePlan.saved.data
        c[PlaceBook.namesKey] = UserDefaults.standard.dictionary(forKey: PlaceBook.namesKey) as? [String: String] ?? [:]
        c[MorningTodo.namesKey] = MorningTodo.names
        try? WCSession.default.updateApplicationContext(c)
    }

    /// the SmartThings sign-in the PC put into Documents/smartthings.json (scripts/smartthings_setup.py)
    @discardableResult
    func importCloud() -> Bool {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("smartthings.json")
        guard let data = try? Data(contentsOf: url), let new = SmartThings.decode(data) else { return false }
        if let old = SmartThings.auth, old.issued >= new.issued, old.devices == new.devices, old.labels == new.labels { return false }
        SmartThings.auth = new
        DispatchQueue.main.async { self.cloudSignedIn = new.issued }
        return true
    }

    /// when SmartThings was signed in (for the Lamps page)
    @Published var cloudSignedIn: Double? = SmartThings.auth?.issued

    var lampKindsText: String {
        let list = GestureKind.allCases.filter(lampKinds.contains)
        return list.isEmpty ? "Off" : list.map(\.title).joined(separator: ", ")
    }

    /// a switch the watch reports, or the test button's
    func lampSwitched(_ o: [String: Any], reason: String? = nil) {
        let e = LampEvent(o, reason: reason)
        add(e)
        var line: [String: Any] = ["type": "lamp", "kind": e.reason, "t": e.t, "ok": e.ok, "on": e.on,
                                   "count": e.count, "total": e.total, "ms": e.ms, "route": e.route, "target": e.target]
        if let err = e.error { line["error"] = err }
        append(line)
    }

    // MARK: input

    /// codes from the watch (the newest 30, again every second: only new ones count)
    func receive(_ codes: [String]) {
        var known = Set(detections.map(\.id))
        for code in codes {
            guard let hit = GestureHit(code: code) else { continue }
            let d = Detection(kind: hit.kind, t: hit.t, score: hit.score)
            guard !known.contains(d.id) else { continue }
            known.insert(d.id)
            detections.append(d)
            append(["type": "detected", "kind": hit.kind.rawValue, "t": hit.t, "score": hit.score])
        }
        detections.sort { $0.t < $1.t }
    }

    func mark(_ d: Detection, mine: Bool) {
        guard let i = detections.firstIndex(where: { $0.id == d.id }) else { return }
        detections[i].mine = detections[i].mine == mine ? nil : mine
        append(["type": "mark", "kind": d.kind.rawValue, "t": d.t, "mine": detections[i].mine.map { $0 ? "yes" : "no" } ?? "clear"])
    }

    func missed(_ kind: GestureKind) {
        let t = Date().timeIntervalSince1970
        misses[kind, default: []].append(t)
        append(["type": "missed", "kind": kind.rawValue, "t": t])
        ProbeStore.shared.send(ProbeLink.missedPrefix + kind.rawValue)      // the watch keeps the last 12 s of motion
    }

    func undoMissed(_ kind: GestureKind) {
        guard let t = misses[kind]?.popLast() else { return }
        append(["type": "unmissed", "kind": kind.rawValue, "t": t])
    }

    func setVerdict(_ kind: GestureKind, _ v: String) {
        let next = verdicts[kind] == v ? "" : v
        verdicts[kind] = next.isEmpty ? nil : next
        append(["type": "verdict", "kind": kind.rawValue, "value": next, "t": Date().timeIntervalSince1970])
    }

    private func add(_ e: LampEvent) {
        lampLog.append(e)
        if lampLog.count > 100 { lampLog.removeFirst(lampLog.count - 100) }
    }

    func tally(_ kind: GestureKind) -> Tally {
        var t = Tally()
        for d in detections where d.kind == kind {
            t.detected += 1
            if d.mine == true { t.hits += 1 }
            if d.mine == false { t.falses += 1 }
        }
        t.misses = misses[kind]?.count ?? 0
        return t
    }

    // MARK: file

    private func append(_ object: [String: Any]) {
        var o = object
        o["logged"] = Date().timeIntervalSince1970
        guard var data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let url = Self.file
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: data)
    }

    private func load() {
        guard let text = try? String(contentsOf: Self.file, encoding: .utf8) else { return }
        var byID: [String: Detection] = [:]
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = o["type"] as? String else { continue }
            if type == "lamp" {
                add(LampEvent(o))
                continue
            }
            guard let kind = GestureKind(rawValue: o["kind"] as? String ?? "") else { continue }
            let t = o["t"] as? Double ?? 0
            switch type {
            case "detected":
                let d = Detection(kind: kind, t: t, score: o["score"] as? Double ?? 0)
                byID[d.id] = d
            case "mark":
                let id = Detection(kind: kind, t: t, score: 0).id
                let m = o["mine"] as? String
                byID[id]?.mine = m == "yes" ? true : (m == "no" ? false : nil)
            case "missed":
                misses[kind, default: []].append(t)
            case "unmissed":
                if let i = misses[kind]?.lastIndex(of: t) { misses[kind]?.remove(at: i) }
            case "verdict":
                let v = o["value"] as? String ?? ""
                verdicts[kind] = v.isEmpty ? nil : v
            default:
                break
            }
        }
        detections = byID.values.sorted { $0.t < $1.t }
    }
}

/// Try each gesture, then say whether each detection was you, and what it missed.
struct GestureLabView: View {
    @ObservedObject private var lab = GestureLab.shared

    var body: some View {
        List {
            Section {
                Text("Do a gesture: the watch buzzes and shows its name when it detects one. Below, mark each detection ✓ (you did it) or ✗ (it fired by itself). Did it and nothing happened? Tap \"Missed\" on that gesture. Rate each one 👍 or 👎.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                NavigationLink {
                    LampsView()
                } label: {
                    HStack {
                        Label("Lamps", systemImage: "lightbulb")
                        Spacer()
                        Text(lab.lampKindsText).foregroundStyle(lab.lampKinds.isEmpty ? Color.secondary : Color.yellow)
                    }
                }
            }
            Section("Detections") {
                if lab.detections.isEmpty {
                    Text("None yet. The watch must be near and the probe running.").foregroundStyle(.secondary)
                }
                ForEach(Array(lab.detections.suffix(60).reversed())) { d in
                    detectionRow(d)
                }
            }
            Section("Gestures") {
                ForEach(GestureKind.allCases) { k in
                    gestureRow(k)
                }
            }
        }
        .navigationTitle("Gesture lab")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func detectionRow(_ d: GestureLab.Detection) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.kind.title).font(.subheadline.weight(.semibold))
                Text("\(Date(timeIntervalSince1970: d.t).formatted(date: .omitted, time: .standard)) · score \(String(format: "%.2f", d.score))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            markButton("✓", on: d.mine == true, color: .green) { lab.mark(d, mine: true) }
            markButton("✗", on: d.mine == false, color: .red) { lab.mark(d, mine: false) }
        }
    }

    private func markButton(_ label: String, on: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.headline).frame(width: 34, height: 30)
                .background(on ? color.opacity(0.85) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(on ? Color.white : color)
        }
        .buttonStyle(.plain)
    }

    private func gestureRow(_ k: GestureKind) -> some View {
        let t = lab.tally(k)
        let verdict = lab.verdicts[k]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(k.title).font(.headline)
                if lab.lampKinds.contains(k) { Image(systemName: "lightbulb.fill").foregroundStyle(.yellow).font(.caption) }
                Spacer()
                markButton("👍", on: verdict == "good", color: .green) { lab.setVerdict(k, "good") }
                markButton("👎", on: verdict == "bad", color: .red) { lab.setVerdict(k, "bad") }
            }
            Text(k.how).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Text("detected \(t.detected) · ✓ \(t.hits) · ✗ \(t.falses) · missed \(t.misses)")
                    .font(.caption).monospacedDigit()
                Spacer()
                if t.misses > 0 {
                    Button("Undo") { lab.undoMissed(k) }.font(.caption).buttonStyle(.borderless)
                }
                Button("Missed") { lab.missed(k) }.font(.caption).buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 2)
    }
}
