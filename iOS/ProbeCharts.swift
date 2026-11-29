import SwiftUI

/// One live value: everything saved on this iPhone (live log, and for Health values the recorded samples)
/// followed by what arrives now, in the science chart.
struct ProbeKeyChart: View {
    let key: String
    @ObservedObject private var store = ProbeStore.shared
    @State private var saved: TimeSeries?

    var body: some View {
        let series = merged()
        let unit: String = store.units[key] ?? ""
        return VStack(alignment: .leading, spacing: 4) {
            ScienceChart(title: ProbeStore.label(of: key), unit: unit, series: series, live: true, presets: ChartPreset.liveWithHistory)
            if saved == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading the saved history…").font(.caption2).foregroundStyle(.secondary)
                }
            } else if let first = series.t.first {
                Text("\(series.t.count.formatted()) values since \(Date(timeIntervalSince1970: first).formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(maxHeight: .infinity, alignment: .top)
        .navigationTitle(ProbeStore.label(of: key))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let k = key
            saved = await Task.detached(priority: .userInitiated) { ProbeStore.savedHistory(key: k) }.value
        }
    }

    /// the saved history, then the values that arrived since (the log holds those too: no moment twice)
    private func merged() -> TimeSeries {
        let history: [(Date, Double)] = store.history[key] ?? []
        var out = saved ?? TimeSeries()
        let lastSaved = out.t.last ?? -Double.infinity
        for (d, v) in history {
            let t = d.timeIntervalSince1970
            if t > lastSaved + 0.001 {
                out.t.append(t)
                out.v.append(v)
            }
        }
        return out
    }
}

/// One recorded stream: any column (or, for Health, any type) in the science chart, and its newest raw lines.
struct ProbeStreamView: View {
    let dir: URL
    let stream: String
    @State private var data: ProbeStreamData?
    @State private var column = 1
    @State private var healthType = ""
    @State private var showRows = false

    var body: some View {
        Group {
            if let d = data {
                loaded(d)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Reading the files…").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(ProbeFormat.title(of: stream))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showRows = true } label: { Image(systemName: "tablecells") }
                    .disabled(data == nil)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .sheet(isPresented: $showRows) {
            if let d = data { NewestRows(data: d) }
        }
        .task { await reload() }
    }

    @ViewBuilder private func loaded(_ d: ProbeStreamData) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            selector(d)
            if stream == ProbeFormat.health {
                let series = d.health[healthType] ?? TimeSeries()
                ScienceChart(title: healthType, unit: d.healthUnits[healthType] ?? "", series: series)
            } else if d.numericColumns.contains(column) {
                let name = column < d.columns.count ? d.columns[column] : "value"
                ScienceChart(title: name, unit: ProbeStreamData.unit(of: name), series: d.series(column: column))
            } else {
                Text("No numeric column in this stream.").foregroundStyle(.secondary)
            }
            Text(summary(d)).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// which column (or Health type) the chart shows
    @ViewBuilder private func selector(_ d: ProbeStreamData) -> some View {
        if stream == ProbeFormat.health {
            let types = d.health.keys.sorted()
            Picker("Type", selection: $healthType) {
                ForEach(types, id: \.self) { t in
                    Text("\(t) (\(d.health[t]?.t.count ?? 0))").tag(t)
                }
            }
            .pickerStyle(.menu)
        } else {
            Picker("Column", selection: $column) {
                ForEach(d.numericColumns, id: \.self) { i in
                    Text(i < d.columns.count ? d.columns[i] : "col \(i)").tag(i)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private func summary(_ d: ProbeStreamData) -> String {
        let read = ByteCountFormatter.string(fromByteCount: d.loadedBytes, countStyle: .file)
        let all = ByteCountFormatter.string(fromByteCount: d.bytes, countStyle: .file)
        let part = d.loadedBytes < d.bytes ? " (newest \(read) of \(all); every line is in the files and zips)" : " (\(all))"
        return "\(d.totalLines.formatted()) lines\(part)"
    }

    private func reload() async {
        let dir = self.dir, stream = self.stream
        let loaded = await Task.detached(priority: .userInitiated) { ProbeStreamData.load(segment: dir, stream: stream) }.value
        data = loaded
        if let first = loaded.numericColumns.first, !loaded.numericColumns.contains(column) { column = first }
        if loaded.health[healthType] == nil {
            healthType = loaded.health.keys.contains("HeartRate") ? "HeartRate" : (loaded.health.keys.sorted().first ?? "")
        }
    }
}

/// The newest raw lines of a stream, as recorded.
private struct NewestRows: View {
    let data: ProbeStreamData

    var body: some View {
        NavigationStack {
            List {
                Text(data.columns.joined(separator: ", "))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                ForEach(Array(data.newest.reversed().enumerated()), id: \.offset) { item in
                    Text(item.element).font(.system(size: 10, design: .monospaced))
                }
            }
            .navigationTitle("Newest rows")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
