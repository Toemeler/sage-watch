import SwiftUI
import Charts

/// A button that builds zips (at most 30 MB each) off the main thread, then a share button for all of them.
struct ZipShareRow: View {
    let title: String
    let make: () throws -> [URL]
    @State private var urls: [URL] = []
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        if urls.isEmpty {
            Button(busy ? "Zipping…" : title) { build() }
                .disabled(busy)
        } else {
            ShareLink(items: urls) {
                Label(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) zips (max 30 MB each)",
                      systemImage: "square.and.arrow.up")
            }
            Button("Zip again") { build() }.font(.footnote)
        }
        if let error { Text(error).font(.footnote).foregroundStyle(.red) }
    }

    private func build() {
        busy = true
        error = nil
        urls = []
        let work = make
        Task {
            let result: Result<[URL], Error> = await Task.detached(priority: .userInitiated) {
                Result { try work() }
            }.value
            busy = false
            switch result {
            case .success(let u): urls = u
            case .failure(let e): error = e.localizedDescription
            }
        }
    }
}

/// One point of a probe chart.
struct ProbePoint: Identifiable {
    let id: Int
    let t: Date
    let v: Double
    /// which unbroken stretch of recording the point belongs to (the line breaks between stretches)
    var seg = 0
}

/// The data lab (test build): everything the watch's probe sends, live and recorded.
struct ProbeView: View {
    @ObservedObject private var store = ProbeStore.shared
    @ObservedObject private var receiver = Receiver.shared
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        NavigationStack {
            List {
                controlSection
                if !store.wave.isEmpty { waveSection }
                ForEach(store.groups, id: \.self) { g in
                    groupSection(g)
                }
                filesSection
            }
            .navigationTitle("Data lab")
            .refreshable { receiver.reload() }
            .onAppear { receiver.reload() }
            .task { await updater.check() }      // a new build shows as "Update to build N"
        }
    }

    // MARK: control

    private var controlSection: some View {
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                liveRow(now: tl.date)
            }
            if !receiver.watchPaired || !receiver.watchAppInstalled {
                Text(receiver.watchPaired ? "The watch app is not installed (Watch app › Available Apps)." : "No paired watch found yet.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            updateRow
            NavigationLink {
                LampsView()
            } label: {
                Label("Lamps", systemImage: "lightbulb")
            }
            NavigationLink {
                WakeView()
            } label: {
                Label("Wake up", systemImage: "alarm")
            }
            NavigationLink {
                PlacesView()
            } label: {
                Label("Places", systemImage: "mappin.and.ellipse")
            }
            NavigationLink {
                RoomsView()
            } label: {
                Label("Rooms", systemImage: "checklist")
            }
            NavigationLink {
                GestureLabView()
            } label: {
                Label("Gesture lab", systemImage: "hand.wave")
            }
            Button("Open on the watch and start") { store.startOnWatch() }
            HStack {
                Button("Start") { store.send(ProbeLink.start) }.buttonStyle(.bordered)
                Button("Send files") { store.send(ProbeLink.ship) }.buttonStyle(.bordered)
                Button("Status") { store.send(ProbeLink.status) }.buttonStyle(.bordered)
            }
            .font(.footnote)
            if let s = store.status {
                Text(s).font(.footnote).foregroundStyle(Theme.muted)
            }
            if store.logFile != nil {
                ZipShareRow(title: "Zip live log · \(ByteCountFormatter.string(fromByteCount: store.logBytes, countStyle: .file)) today",
                            make: { try ProbeStore.zipLog() })
            }
        } header: {
            Text("Watch probe")
        } footer: {
            Text("The probe records every sensor and Health type the watch has. Live values arrive once a second while this app is open and are logged on this iPhone; the files arrive every 10 minutes and are listed below (also in Files › On My iPhone › Sage).")
        }
    }

    /// over the air: the newest CI build, installed through SideStore
    @ViewBuilder private var updateRow: some View {
        if updater.updateAvailable {
            Button {
                updater.install()
            } label: {
                Label("Update to build \(updater.latestBuild ?? 0)", systemImage: "arrow.down.circle.fill")
            }
        } else {
            Button(updater.checking ? "Checking for updates…" : "Check for update (build \(updater.installedBuild))") {
                Task { await updater.check() }
            }
            .disabled(updater.checking)
        }
        if let s = updater.status {
            Text(s).font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    private func liveRow(now: Date) -> some View {
        let age: Double? = store.lastSnapshot.map { now.timeIntervalSince($0) }
        let live: Bool = (age ?? 99) < 3
        let text: String
        if let age {
            text = live ? "Live · \(store.snapshots) snapshots" : "Last snapshot \(Int(age)) s ago"
        } else {
            text = "No live data yet"
        }
        return HStack {
            Circle().fill(live ? Theme.sage : Theme.muted).frame(width: 8, height: 8)
            Text(text).foregroundStyle(Theme.ivory)
            Spacer()
            if let since = store.watchSince {
                Text("since \(since.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }

    // MARK: live values

    private var waveSection: some View {
        Section {
            let points: [ProbePoint] = store.wave.enumerated().map { ProbePoint(id: $0.offset, t: Date(timeIntervalSince1970: Double($0.offset) / 50), v: Double($0.element)) }
            Chart(points) { p in
                LineMark(x: .value("Sample", p.id), y: .value("g", p.v))
                    .foregroundStyle(Theme.sage)
            }
            .chartXAxis(.hidden)
            .frame(height: 140)
        } header: {
            Text("Wrist acceleration |a| · last 10 s at 50 Hz")
        }
    }

    private func groupSection(_ g: String) -> some View {
        Section {
            ForEach(store.keys(in: g), id: \.self) { key in
                valueRow(key)
            }
        } header: {
            Text(ProbeStore.groupTitle(g))
        }
    }

    @ViewBuilder private func valueRow(_ key: String) -> some View {
        let value: ProbeValue? = store.latest[key]
        let unit: String = store.units[key] ?? ""
        let shown: String = unit.isEmpty ? (value?.display ?? "–") : "\(value?.display ?? "–") \(unit)"
        let label = HStack {
            Text(ProbeStore.label(of: key)).foregroundStyle(Theme.ivory)
            Spacer()
            Text(shown)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Theme.muted)
        }
        if value?.number != nil {
            NavigationLink { ProbeKeyChart(key: key) } label: { label }
        } else {
            label
        }
    }

    // MARK: recorded files

    private var filesSection: some View {
        let probes: [Segment] = receiver.segments.filter { $0.id.hasPrefix(ProbeFormat.segmentPrefix) }
        return Section {
            if probes.isEmpty {
                Text("No probe files yet. They arrive every 10 minutes while the probe runs, or tap Send files.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            ForEach(probes) { seg in
                NavigationLink {
                    ProbeSegmentView(segment: seg)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(seg.title).foregroundStyle(Theme.ivory)
                        Text(seg.detail).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) { receiver.delete(seg) } label: { Label("Delete", systemImage: "trash") }
                }
            }
        } header: {
            Text("Recorded on this iPhone")
        } footer: {
            if let t = receiver.lastReceived {
                Text("Last file \(t.formatted(date: .omitted, time: .standard))")
            }
        }
    }
}

/// One probe run as recorded on the iPhone: its streams and the watch's description of itself.
struct ProbeSegmentView: View {
    struct StreamInfo: Identifiable {
        let id: String
        let files: Int
        let bytes: Int64
    }

    struct MetaRow: Identifiable {
        let id: String
        let value: String
    }

    let segment: Segment
    @State private var streams: [StreamInfo] = []
    @State private var metaRows: [MetaRow] = []

    private var dir: URL { Receiver.root.appendingPathComponent(segment.id, isDirectory: true) }

    var body: some View {
        let seg = segment
        List {
            Section {
                ZipShareRow(title: "Zip this run to share", make: { try Receiver.zip(seg) })
            } footer: {
                Text("Large runs are split into several zips of at most 30 MB each.")
            }
            Section("Streams") {
                if streams.isEmpty { Text("No CSV files yet.").foregroundStyle(Theme.muted) }
                ForEach(streams) { s in
                    NavigationLink {
                        ProbeStreamView(dir: dir, stream: s.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ProbeFormat.title(of: s.id)).foregroundStyle(Theme.ivory)
                            Text("\(s.files) files · \(ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .file))")
                                .font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            Section("Watch") {
                ForEach(metaRows) { r in
                    HStack {
                        Text(r.id).font(.footnote)
                        Spacer()
                        Text(r.value).font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.trailing)
                    }
                }
            }
        }
        .navigationTitle(segment.title)
        .onAppear(perform: load)
    }

    private static func rows(of meta: [String: Any]) -> [MetaRow] {
        var rows: [MetaRow] = []
        for key in meta.keys.sorted() {
            let v = meta[key]
            if let d = v as? [String: Any] {
                for k in d.keys.sorted() {
                    let on: Bool = (d[k] as? Bool) ?? ((d[k] as? NSNumber)?.boolValue ?? false)
                    rows.append(MetaRow(id: "sensor \(k)", value: on ? "yes" : "no"))
                }
            } else if let list = v as? [String] {
                rows.append(MetaRow(id: key, value: list.isEmpty ? "none" : list.joined(separator: "\n")))
            } else if let v {
                rows.append(MetaRow(id: key, value: "\(v)"))
            }
        }
        return rows
    }

    private func load() {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        var files: [String: Int] = [:]
        var bytes: [String: Int64] = [:]
        for n in names {
            guard let s = RecordingFormat.stream(ofFile: n) else { continue }
            files[s, default: 0] += 1
            let size = ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(n).path))?[.size] as? NSNumber)?.int64Value ?? 0
            bytes[s, default: 0] += size
        }
        let order = ProbeFormat.all
        let sortedKeys = files.keys.sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
        streams = sortedKeys.map { StreamInfo(id: $0, files: files[$0] ?? 0, bytes: bytes[$0] ?? 0) }
        metaRows = Self.rows(of: Receiver.meta(in: dir))
    }
}
