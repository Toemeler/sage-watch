import SwiftUI

/// The bulbs as the iPhone sees them, switched directly over the home network.
@MainActor
final class LampBoard: ObservableObject {
    static let shared = LampBoard()

    struct Bulb {
        var on: Bool?
        var dim: Double = 100
        var reachable = false
    }

    @Published private(set) var bulbs: [String: Bulb] = [:]
    @Published private(set) var names: [String: String] = Lamp.names
    @Published private(set) var checking = false
    @Published private(set) var note: String?

    func refresh() async {
        checking = true
        let p = await Lamp.pilots()
        for ip in Lamp.bulbs {
            var b = bulbs[ip] ?? Bulb()
            b.reachable = p[ip] != nil
            if let r = p[ip] {
                b.on = r["state"] as? Bool
                if let d = r["dimming"] as? Int { b.dim = Double(d) }
            }
            bulbs[ip] = b
        }
        let missing = Lamp.bulbs.filter { p[$0] == nil }.count
        note = p.isEmpty ? "No lamp answers (home Wi-Fi? Local Network allowed in Settings › Sage Data?)"
            : (missing > 0 ? "\(missing) lamp(s) do not answer" : nil)
        checking = false
    }

    func set(_ ips: [String], on: Bool) async {
        for ip in ips { bulbs[ip, default: Bulb()].on = on }
        let ok = await Lamp.set(ips, ["state": on])
        settle(ips, ok)
    }

    func dim(_ ip: String, _ value: Double) async {
        bulbs[ip, default: Bulb()].dim = value
        bulbs[ip, default: Bulb()].on = true
        let ok = await Lamp.set([ip], ["state": true, "dimming": Int(value.rounded())])
        settle([ip], ok)
    }

    func setDim(_ ip: String, _ value: Double) { bulbs[ip, default: Bulb()].dim = value }

    private func settle(_ ips: [String], _ ok: Set<String>) {
        for ip in ips { bulbs[ip, default: Bulb()].reachable = ok.contains(ip) }
        let failed = ips.filter { !ok.contains($0) }
        note = failed.isEmpty ? nil : "\(failed.map(Lamp.name).joined(separator: ", ")) did not answer"
    }

    func rename(_ ip: String, _ name: String) {
        var n = Lamp.names
        let clean = name.trimmingCharacters(in: .whitespaces)
        n[ip] = clean.isEmpty ? nil : clean
        Lamp.names = n
        names = n
        GestureLab.shared.pushLamp()
    }
}

/// Lamps: each bulb on/off and its brightness, all on/off, which gesture switches which lamp, the last switches.
struct LampsView: View {
    @ObservedObject private var board = LampBoard.shared
    @ObservedObject private var lab = GestureLab.shared
    @State private var renaming: String?
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                HStack {
                    Button("All on") { Task { await board.set(Lamp.bulbs, on: true) } }
                        .buttonStyle(.borderedProminent).tint(.yellow).foregroundStyle(.black)
                    Button("All off") { Task { await board.set(Lamp.bulbs, on: false) } }
                        .buttonStyle(.bordered)
                    Spacer()
                    if board.checking { ProgressView() }
                    Button { Task { await board.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                }
                ForEach(Lamp.bulbs, id: \.self) { ip in bulbRow(ip) }
                if let n = board.note { Text(n).font(.footnote).foregroundStyle(.orange) }
            } header: {
                Text("Lamps")
            } footer: {
                Text("Straight from the iPhone over the home Wi-Fi. Tap a name to rename it. The watch has buttons too (All, 1, 2, 3).")
            }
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
            } header: {
                Text("Gestures")
            } footer: {
                Text("Each gesture can switch all lamps or one. Silent: the watch only shows \"on\", \"off\" or \"failed\". It reaches the lamps itself when watchOS allows it (route \"direct\"), else through the iPhone.")
            }
            Section {
                HStack {
                    Image(systemName: lab.cloudSignedIn == nil ? "icloud.slash" : "icloud")
                        .foregroundStyle(lab.cloudSignedIn == nil ? Color.secondary : Color.yellow)
                    if let t = lab.cloudSignedIn {
                        Text("SmartThings: \(Lamp.mine.map(Lamp.name).joined(separator: ", ")) · signed in \(Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("SmartThings: not set up")
                    }
                }
                .font(.subheadline)
            } header: {
                Text("Without the iPhone")
            } footer: {
                Text("The watch switches your lamp through SmartThings when the iPhone is not reachable (or does not answer in 2.5 s). Set up once on the PC: scripts/smartthings_setup.py. Only your lamp; the others are never switched from the watch.")
            }
            Section("Last switches from the watch") {
                if lab.lampLog.isEmpty { Text("None yet.").foregroundStyle(.secondary) }
                ForEach(Array(lab.lampLog.suffix(12).reversed())) { e in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(Lamp.targetName(e.target)) \(e.ok ? (e.on ? "on" : "off") : "failed") · \(e.reason) · \(e.route) · \(e.ms) ms")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(e.ok && e.error == nil ? Color.primary : Color.orange)
                        Text(Date(timeIntervalSince1970: e.t).formatted(date: .omitted, time: .standard) + (e.error.map { " · \($0)" } ?? ""))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Lamps")
        .navigationBarTitleDisplayMode(.inline)
        .task { await board.refresh() }
        .refreshable { await board.refresh() }
        .alert("Rename lamp", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let ip = renaming { board.rename(ip, newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func bulbRow(_ ip: String) -> some View {
        let b = board.bulbs[ip] ?? LampBoard.Bulb()
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(!b.reachable ? Color.red : (b.on == true ? Color.yellow : Color.secondary.opacity(0.4)))
                    .frame(width: 10, height: 10)
                Button {
                    newName = board.names[ip] ?? ""
                    renaming = ip
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(board.names[ip] ?? Lamp.name(ip)).foregroundStyle(Color.primary)
                        Text(ip).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
                Spacer()
                Toggle("", isOn: Binding(get: { b.on == true }, set: { v in Task { await board.set([ip], on: v) } }))
                    .labelsHidden().tint(.yellow)
            }
            HStack(spacing: 6) {
                Image(systemName: "sun.min").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { b.dim }, set: { board.setDim(ip, $0) }), in: 10...100, step: 1) { editing in
                    if !editing { Task { await board.dim(ip, board.bulbs[ip]?.dim ?? 100) } }
                }
                .tint(.yellow)
                Text("\(Int(b.dim)) %").font(.caption).monospacedDigit().frame(width: 42, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Which gesture switches which lamp: off, all lamps, or one bulb.
struct LampGesturesView: View {
    @ObservedObject private var lab = GestureLab.shared
    @ObservedObject private var board = LampBoard.shared

    var body: some View {
        List {
            Section {
                ForEach(GestureKind.allCases) { k in
                    VStack(alignment: .leading, spacing: 2) {
                        Picker(selection: Binding(get: { lab.lampTargets[k] ?? "" },
                                                  set: { lab.setLamp(k, target: $0.isEmpty ? nil : $0) })) {
                            Text("Off").tag("")
                            // the watch only switches its own lamp (Tom's); the others are left alone
                            ForEach(Lamp.mine, id: \.self) { ip in Text(board.names[ip] ?? Lamp.name(ip)).tag(ip) }
                        } label: {
                            Text(k.title)
                        }
                        .tint(lab.lampTargets[k] == nil ? Color.secondary : Color.yellow)
                        Text(k.how).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Pinch ×2 is decided right after the second pinch while it switches a lamp (faster, and a third jolt cannot turn it into Pinch ×3); Pinch ×3 is then not detected unless it switches a lamp too. Apple double tap needs the watch screen on.")
            }
        }
        .navigationTitle("Lamp gestures")
        .navigationBarTitleDisplayMode(.inline)
    }
}
