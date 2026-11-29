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
            error = o[LampLink.errorKey] as? String
        }
    }
    @Published private(set) var lampLog: [LampEvent] = []        // newest last
    /// the gestures that switch the lamp (none: the lamp is never switched)
    @Published private(set) var lampKinds: Set<GestureKind>
    private static let lampKindsKey = "lampGestures"

    static var file: URL { ProbeStore.logRoot.appendingPathComponent("gestures.jsonl") }

    private init() {
        lampKinds = Set((UserDefaults.standard.stringArray(forKey: Self.lampKindsKey) ?? []).compactMap(GestureKind.init(rawValue:)))
        load()
    }

    // MARK: lamp

    func setLamp(_ kind: GestureKind, _ on: Bool) {
        if on { lampKinds.insert(kind) } else { lampKinds.remove(kind) }
        let raw = GestureKind.allCases.filter(lampKinds.contains).map(\.rawValue)
        UserDefaults.standard.set(raw, forKey: Self.lampKindsKey)
        append(["type": "lampGestures", "kinds": raw, "t": Date().timeIntervalSince1970])
        pushLampKinds()
    }

    func clearLamp() {
        for k in lampKinds { setLamp(k, false) }
    }

    /// tells the watch (application context: arrives even when the watch app runs later)
    func pushLampKinds() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let raw = GestureKind.allCases.filter(lampKinds.contains).map(\.rawValue)
        try? WCSession.default.updateApplicationContext([LampLink.gesturesSettingKey: raw])
    }

    var lampKindsText: String {
        let list = GestureKind.allCases.filter(lampKinds.contains)
        return list.isEmpty ? "Off" : list.map(\.title).joined(separator: ", ")
    }

    /// a switch the watch reports, or the test button's
    func lampSwitched(_ o: [String: Any], reason: String? = nil) {
        let e = LampEvent(o, reason: reason)
        add(e)
        var line: [String: Any] = ["type": "lamp", "kind": e.reason, "t": e.t, "ok": e.ok, "on": e.on,
                                   "count": e.count, "total": e.total, "ms": e.ms, "route": e.route]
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
            LampSection()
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

/// The lamp: which gestures switch it, a test switch here, and the last switches as the watch saw them.
private struct LampSection: View {
    @ObservedObject private var lab = GestureLab.shared
    @State private var reach: String?
    @State private var busy = false

    var body: some View {
        Section {
            NavigationLink {
                LampGesturesView()
            } label: {
                HStack {
                    Text("Switch with")
                    Spacer()
                    Text(lab.lampKindsText).foregroundStyle(lab.lampKinds.isEmpty ? Color.secondary : Color.yellow)
                }
            }
            HStack {
                Text(reach ?? "Lamp: not checked yet").font(.subheadline)
                Spacer()
                Button("Check") { Task { await check() } }.buttonStyle(.bordered).disabled(busy)
                Button("Switch") {
                    Task {
                        busy = true
                        let r = await LampSwitcher.shared.toggle(id: UUID().uuidString)
                        lab.lampSwitched(r, reason: "test button")
                        busy = false
                    }
                }
                .buttonStyle(.borderedProminent).disabled(busy)
            }
            ForEach(Array(lab.lampLog.suffix(8).reversed())) { e in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(e.ok ? (e.on ? "On" : "Off") : "Failed") · \(e.reason) · \(e.route) · \(e.count)/\(e.total) · \(e.ms) ms")
                        .font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(e.ok && e.error == nil ? Color.primary : Color.orange)
                    Text(Date(timeIntervalSince1970: e.t).formatted(date: .omitted, time: .standard) + (e.error.map { " · \($0)" } ?? ""))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Lamp")
        } footer: {
            Text("The watch taps once when it sees the gesture, then rises (on) or falls (off) as soon as a lamp took it, or buzzes if nothing worked within 8 s. It reaches the lamps itself when watchOS allows it (route \"direct\"), else through the iPhone, which must be near and on the home Wi-Fi. Times are from the gesture to the lamp.")
        }
        .task { await check() }
    }

    private func check() async {
        busy = true
        let s = await Lamp.status()
        reach = s.count == 0 ? "Lamp not reachable\(s.why.map { " (\($0))" } ?? "")" : "\(s.count) of \(Lamp.bulbs.count) bulbs · \(s.on ? "on" : "off")"
        busy = false
    }
}

/// Which gestures switch the lamp: none, one or several.
private struct LampGesturesView: View {
    @ObservedObject private var lab = GestureLab.shared

    var body: some View {
        List {
            Section {
                Button {
                    lab.clearLamp()
                } label: {
                    HStack {
                        Text("Off (no gesture)").foregroundStyle(Color.primary)
                        Spacer()
                        if lab.lampKinds.isEmpty { Image(systemName: "checkmark").foregroundStyle(.yellow) }
                    }
                }
            }
            Section {
                ForEach(GestureKind.allCases) { k in
                    Button {
                        lab.setLamp(k, !lab.lampKinds.contains(k))
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(k.title).foregroundStyle(Color.primary)
                                Text(k.how).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if lab.lampKinds.contains(k) { Image(systemName: "checkmark").foregroundStyle(.yellow) }
                        }
                    }
                }
            } footer: {
                Text("Pinch ×2 is decided right after the second pinch while it switches the lamp (faster, and a third jolt cannot turn it into Pinch ×3); Pinch ×3 is then not detected unless it switches the lamp too. Apple double tap needs the watch screen on.")
            }
        }
        .navigationTitle("Lamp gestures")
        .navigationBarTitleDisplayMode(.inline)
    }
}
