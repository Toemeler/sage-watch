import SwiftUI

/// The lamp: whether the switch on the internet is connected, the lights to pick from on the watch, and the spare way
/// through this iPhone. The lamp is not switched from here.
struct FlowLampPage: View {
    enum Finding: Equatable {
        case looking
        case mine(LampState)
        /// the user has to say that this is theirs
        case unknown(BulbOwner)
        case trouble(LampFault)
    }

    let bulb: FlowBulb
    let web: FlowSwitchWay
    @State private var finding: Finding
    /// what the lamp does, over the switch; nil: being asked
    @State private var told: Finding?
    @State private var connected: Bool
    @State private var presets: [LampPreset]
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    init(bulb: FlowBulb, web: FlowSwitchWay = .mine, finding: Finding = .looking) {
        self.bulb = bulb
        self.web = web
        _finding = State(initialValue: finding)
        _connected = State(initialValue: web.key() != nil)
        _presets = State(initialValue: bulb.memory.presets)
    }

    private var others: [LampPreset] { LampPreset.all.filter { p in !presets.contains { $0.tint == p.tint } } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    link
                } header: {
                    Text("Schalter im Internet")
                } footer: {
                    Text(connected ? "Darüber schaltet die Uhr die Lampe auch ohne iPhone." : "Damit schaltet die Uhr die Lampe auch ohne iPhone.")
                }
                Section {
                    ForEach(presets) { row($0) }
                        .onMove { presets.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { if presets.count > LampPreset.number.lowerBound { presets.remove(atOffsets: $0) } }
                        .deleteDisabled(presets.count <= LampPreset.number.lowerBound)
                } header: {
                    Text("Auf der Uhr")
                } footer: {
                    Text("Drei bis fünf. Zum Entfernen nach links wischen, zum Sortieren halten und ziehen.")
                }
                Section("Weitere") {
                    ForEach(others) { p in
                        Button { withAnimation { presets.append(p) } } label: {
                            HStack {
                                row(p)
                                Image(systemName: "plus.circle.fill").foregroundStyle(presets.count < LampPreset.number.upperBound ? .green : .secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(presets.count >= LampPreset.number.upperBound)
                    }
                }
                Section {
                    lamp
                } header: {
                    Text("Ersatzweg im WLAN")
                } footer: {
                    Text("Nur falls das Internet ausfällt: Dann schaltet dieses iPhone die Lampe für die Uhr.")
                }
            }
            .navigationTitle("Licht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } } }
            .confirmationDialog("Schalter von diesem iPhone entfernen?", isPresented: $removing, titleVisibility: .visible) {
                Button("Entfernen", role: .destructive) {
                    SwitchStore.shared.keep(nil)
                    connected = false
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: presets) { _, now in
            bulb.memory.presets = now
            FlowPhoneLink.shared.offer(now)
        }
        // also after the system's question about the home network
        .task(id: phase) {
            guard phase == .active else { return }
            async let spare: Void = look()
            if connected { told = await Self.ask(web) }
            await spare
        }
    }

    @ViewBuilder
    private var link: some View {
        if connected {
            switch told {
            case nil, .looking?, .unknown?: Text("Wird geprüft …").foregroundStyle(.secondary)
            case let .mine(s)?: LabeledContent("Verbunden", value: Self.text(s))
            case let .trouble(f)?: Text(Self.text(web: f)).foregroundStyle(.secondary)
            }
            Button("Entfernen", role: .destructive) { removing = true }
        } else {
            Label("Öffne die Kamera und halte sie auf deinen Code.", systemImage: "qrcode.viewfinder")
        }
    }

    @ViewBuilder
    private var lamp: some View {
        switch finding {
        case .looking: Text("Wird gesucht …").foregroundStyle(.secondary)
        case .mine(let s): LabeledContent("Verbunden", value: Self.text(s))
        case .unknown(let other):
            Text(bulb.owner == nil ? "Unter der Adresse deiner Lampe antwortet eine WiZ-Lampe. Ist es deine?"
                : "Unter der Adresse deiner Lampe antwortet jetzt eine andere. Bestätige sie nur, wenn du die Lampe ausgetauscht hast.")
            Button("Das ist meine Lampe") {
                bulb.owner = other
                Task { await look() }
            }
        case .trouble(let f): Text(Self.text(f)).foregroundStyle(.secondary)
        }
    }

    private func row(_ p: LampPreset) -> some View {
        HStack(spacing: 14) {
            Circle().fill(Self.colour(p.tint)).frame(width: 26, height: 26)
            Text(p.name)
            Spacer()
        }
        .contentShape(Rectangle())
    }

    private func look() async {
        let found = await Self.find(bulb)
        if !Task.isCancelled { finding = found }
    }

    static func ask(_ web: FlowSwitchWay) async -> Finding {
        do { return .mine(try await web.read(until: Date().addingTimeInterval(LightDesign.lampFails)).state) } catch { return .trouble(LampFault(error)) }
    }

    static func find(_ bulb: FlowBulb, patience: Double = 4) async -> Finding {
        do { return .mine(try await bulb.read(until: Date().addingTimeInterval(patience)).state) } catch {
            guard LampFault(error) == .notMine else { return .trouble(LampFault(error)) }
        }
        do { return .unknown(try await bulb.introduce(until: Date().addingTimeInterval(patience))) } catch { return .trouble(LampFault(error)) }
    }

    /// the same colour as on the watch
    static func colour(_ t: LampTint) -> Color {
        let c = t.shown
        return Color(red: c[0], green: c[1], blue: c[2])
    }

    static func text(_ s: LampState) -> String {
        guard let on = s.on else { return "" }
        return on ? s.level.map { "Lampe an, \($0) %" } ?? "Lampe an" : "Lampe aus"
    }

    static func text(web f: LampFault) -> String {
        switch f {
        case .wrongKey: return "Der Code gilt nicht mehr. Scanne den neuen."
        case .noInternet: return "Kein Internet."
        default: return "Der Schalter antwortet gerade nicht."
        }
    }

    static func text(_ f: LampFault) -> String {
        switch f {
        case .noNetwork: return "Das iPhone ist nicht im WLAN."
        case .notAllowed: return "Erlaube Sage Flow in den Einstellungen unter Datenschutz & Sicherheit das lokale Netzwerk."
        default: return "Die Lampe antwortet nicht. Hat sie Strom, und ist das iPhone zu Hause im WLAN?"
        }
    }
}

/// The user has scanned the code of their switch: asked once, then kept and handed to the watch.
struct SwitchScan: ViewModifier {
    @Binding var page: Bool
    @State private var found: SwitchKey?

    func body(content: Content) -> some View {
        content
            .onOpenURL { link in
                guard let key = SwitchKey(link) else { return }
                let open = page
                page = false
                Task {
                    // the page has to be gone before the question can appear
                    if open { try? await Task.sleep(nanoseconds: 700_000_000) }
                    found = key
                }
            }
            .alert("Diesen Schalter verwenden?", isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } }), presenting: found) { key in
                Button("Verwenden") {
                    SwitchStore.shared.keep(key)
                    FlowPhoneLink.shared.hand(over: key)
                    page = true
                }
                Button("Abbrechen", role: .cancel) {}
            } message: { key in
                Text(verbatim: "\(key.host)\n\nNur bestätigen, wenn du gerade deinen eigenen Code gescannt hast.")
            }
    }
}
