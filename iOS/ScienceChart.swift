import SwiftUI
import Charts
import UIKit

/// A time series: unix times (s, ascending) and values.
struct TimeSeries {
    var t: [Double] = []
    var v: [Double] = []
    var isEmpty: Bool { t.isEmpty }
}

/// What the visible window holds (exact: every sample in the window, not just the drawn ones).
struct WindowStats {
    var n = 0
    var mean = 0.0
    var sd = 0.0
    var min = 0.0
    var max = 0.0
    var first: Double?
    var last: Double?
    var firstT = 0.0
    var lastT = 0.0
}

/// Cuts a series to a window and thins it for drawing: per pixel column the minimum and the maximum, so no peak is
/// ever hidden. Statistics come from all samples in the window.
enum SeriesWindow {
    static func lowerBound(_ a: [Double], _ x: Double) -> Int {
        var lo = 0, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if a[mid] < x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    static func cut(_ s: TimeSeries, from a: Double, to b: Double, buckets: Int) -> ([ProbePoint], WindowStats) {
        var stats = WindowStats()
        guard !s.t.isEmpty, b > a else { return ([], stats) }
        let start = max(0, lowerBound(s.t, a) - 1)
        let end = min(s.t.count, lowerBound(s.t, b) + 1)
        guard start < end else { return ([], stats) }

        var sum = 0.0, sum2 = 0.0
        var lo = Double.infinity, hi = -Double.infinity
        for i in start..<end {
            let t = s.t[i]
            guard t >= a, t <= b else { continue }
            let v = s.v[i]
            guard v.isFinite else { continue }
            if stats.first == nil { stats.first = v; stats.firstT = t }
            stats.last = v
            stats.lastT = t
            stats.n += 1
            sum += v
            sum2 += v * v
            if v < lo { lo = v }
            if v > hi { hi = v }
        }
        if stats.n > 0 {
            let n = Double(stats.n)
            stats.mean = sum / n
            stats.sd = stats.n > 1 ? max(0, (sum2 - n * stats.mean * stats.mean) / (n - 1)).squareRoot() : 0
            stats.min = lo
            stats.max = hi
        }

        var points: [ProbePoint] = []
        let count = end - start
        if count <= buckets * 2 {
            points.reserveCapacity(count)
            for i in start..<end where s.v[i].isFinite {
                points.append(ProbePoint(id: i, t: Date(timeIntervalSince1970: s.t[i]), v: s.v[i]))
            }
            return (points, stats)
        }
        points.reserveCapacity(buckets * 2 + 2)
        let width = (b - a) / Double(buckets)
        var bucket = -1
        var minI = -1, maxI = -1
        func flush() {
            guard minI >= 0 else { return }
            let pair = minI <= maxI ? [minI, maxI] : [maxI, minI]
            for i in pair where points.last?.id != i {
                points.append(ProbePoint(id: i, t: Date(timeIntervalSince1970: s.t[i]), v: s.v[i]))
            }
        }
        for i in start..<end {
            let v = s.v[i]
            guard v.isFinite else { continue }
            let k = Swift.min(buckets - 1, Swift.max(0, Int((s.t[i] - a) / width)))
            if k != bucket {
                flush()
                bucket = k
                minI = i
                maxI = i
            } else {
                if v < s.v[minI] { minI = i }
                if v > s.v[maxI] { maxI = i }
            }
        }
        flush()
        return (points, stats)
    }

    /// centered moving average over `width` seconds (each output sample: the mean of all samples within ±width/2),
    /// for the samples of the window [a, b] and one neighbour on each side
    static func movingAverage(_ s: TimeSeries, width w: Double, from a: Double, to b: Double) -> TimeSeries {
        var out = TimeSeries()
        guard w > 0, !s.t.isEmpty, b > a else { return out }
        let half = w / 2
        let first = max(0, lowerBound(s.t, a) - 1)
        let last = min(s.t.count, lowerBound(s.t, b) + 1)
        guard first < last else { return out }
        out.t.reserveCapacity(last - first)
        out.v.reserveCapacity(last - first)
        var lo = lowerBound(s.t, s.t[first] - half), hi = lo      // the samples in the window: lo..<hi
        var sum = 0.0, n = 0
        for i in first..<last {
            let t = s.t[i]
            while hi < s.t.count && s.t[hi] <= t + half {
                if s.v[hi].isFinite { sum += s.v[hi]; n += 1 }
                hi += 1
            }
            while lo < hi && s.t[lo] < t - half {
                if s.v[lo].isFinite { sum -= s.v[lo]; n -= 1 }
                lo += 1
            }
            if n > 0 {
                out.t.append(t)
                out.v.append(sum / Double(n))
            }
        }
        return out
    }

    /// the mean per interval of `width` seconds, on the local clock (5 min: 12:00, 12:05, ...), at each interval's middle
    static func intervalMean(_ s: TimeSeries, width w: Double, from a: Double, to b: Double,
                             utcOffset: Double = Double(TimeZone.current.secondsFromGMT())) -> TimeSeries {
        var out = TimeSeries()
        guard w > 0, !s.t.isEmpty, b > a else { return out }
        let start = lowerBound(s.t, floor((a + utcOffset) / w) * w - utcOffset)
        let end = lowerBound(s.t, (floor((b + utcOffset) / w) + 1) * w - utcOffset)
        var bin = Double.nan
        var sum = 0.0, n = 0
        func flush() {
            guard n > 0 else { return }
            out.t.append((bin + 0.5) * w - utcOffset)
            out.v.append(sum / Double(n))
        }
        for i in start..<max(start, end) {
            let v = s.v[i]
            guard v.isFinite else { continue }
            let k = floor((s.t[i] + utcOffset) / w)
            if k != bin {
                flush()
                bin = k
                sum = 0
                n = 0
            }
            sum += v
            n += 1
        }
        flush()
        return out
    }

    /// how long without a sample counts as "nothing recorded": 5x the usual spacing of the series, at least 5 s
    static func gapThreshold(_ s: TimeSeries) -> Double {
        let n = s.t.count
        guard n > 2 else { return 5 }
        let step = Swift.max(1, (n - 1) / 4000)
        var d: [Double] = []
        d.reserveCapacity((n - 1) / step + 1)
        var i = 1
        while i < n {
            d.append(s.t[i] - s.t[i - 1])
            i += step
        }
        d.sort()
        return Swift.max(5, d[d.count / 2] * 5)
    }

    /// the stretches of [a, b] with no sample for longer than `threshold` (including before the first and after the
    /// last sample), sorted; at most `limit` of them (the longest)
    static func gaps(_ s: TimeSeries, from a: Double, to b: Double, threshold: Double, limit: Int = 300) -> [ClosedRange<Double>] {
        guard b > a else { return [] }
        guard !s.t.isEmpty else { return [a...b] }
        let start = Swift.max(0, lowerBound(s.t, a) - 1)
        let end = Swift.min(s.t.count, lowerBound(s.t, b) + 1)
        guard start < end else { return [a...b] }
        var out: [ClosedRange<Double>] = []
        if s.t[start] > a + threshold { out.append(a...Swift.min(s.t[start], b)) }
        for i in (start + 1)..<end where s.t[i] - s.t[i - 1] > threshold {
            let lo = Swift.max(s.t[i - 1], a), hi = Swift.min(s.t[i], b)
            if hi > lo { out.append(lo...hi) }
        }
        let lastT = s.t[end - 1]
        if lastT < b - threshold { out.append(Swift.max(lastT, a)...b) }
        if out.count > limit {
            out = Array(out.sorted { ($0.upperBound - $0.lowerBound) > ($1.upperBound - $1.lowerBound) }.prefix(limit))
                .sorted { $0.lowerBound < $1.lowerBound }
        }
        return out
    }

    /// numbers the unbroken stretches: a point after a gap starts a new line
    static func segmented(_ points: [ProbePoint], gaps: [ClosedRange<Double>]) -> [ProbePoint] {
        var out = points
        var g = 0
        for i in out.indices {
            let t = out[i].t.timeIntervalSince1970
            while g < gaps.count && gaps[g].lowerBound < t { g += 1 }
            out[i].seg = g
        }
        return out
    }

    /// the sample nearest to time `x`
    static func nearest(_ s: TimeSeries, _ x: Double) -> Int? {
        guard !s.t.isEmpty else { return nil }
        let i = lowerBound(s.t, x)
        if i <= 0 { return 0 }
        if i >= s.t.count { return s.t.count - 1 }
        return (x - s.t[i - 1]) <= (s.t[i] - x) ? i - 1 : i
    }

    /// a value range with a little room above and below
    static func padded(_ lo: Double, _ hi: Double) -> ClosedRange<Double> {
        if !lo.isFinite || !hi.isFinite { return 0...1 }
        if hi - lo < 1e-9 {
            let pad = Swift.max(abs(lo) * 0.05, 0.5)
            return (lo - pad)...(hi + pad)
        }
        let pad = (hi - lo) * 0.06
        return (lo - pad)...(hi + pad)
    }
}

/// The app's chart: presets, pinch to zoom time (sideways) and values (up-down) separately, drag to pan,
/// double-tap to reset, press and hold for a crosshair with the exact time and value, and the window's statistics.
struct ScienceChart: View {
    let title: String
    let unit: String
    let series: TimeSeries
    /// live charts end at now, recorded ones at their last sample
    var live = false
    var presets: [ChartPreset] = ChartPreset.recorded

    @State private var preset: ChartPreset = .all
    @State private var xWindow: ClosedRange<Double>?        // nil: the preset's window
    @State private var yWindow: ClosedRange<Double>?        // nil: fit to the visible data
    @State private var cursorT: Double?
    @State private var gestureStart: (x: ClosedRange<Double>, y: ClosedRange<Double>)?
    @AppStorage("chart.smoothing") private var smoothingCode = "off"
    @AppStorage("chart.showRaw") private var showRaw = true

    private let buckets = 500

    private var smoothing: Smoothing { Smoothing(code: smoothingCode) }

    private func smoothed(_ x: ClosedRange<Double>) -> TimeSeries? {
        switch smoothing {
        case .off: return nil
        case .moving(let w): return SeriesWindow.movingAverage(series, width: w, from: x.lowerBound, to: x.upperBound)
        case .interval(let w): return SeriesWindow.intervalMean(series, width: w, from: x.lowerBound, to: x.upperBound)
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: live ? 1 : 3600)) { tl in
            content(now: tl.date.timeIntervalSince1970)
        }
    }

    private func content(now: Double) -> some View {
        let x = currentX(now: now)
        let (points, stats) = SeriesWindow.cut(series, from: x.lowerBound, to: x.upperBound, buckets: buckets)
        let avgSeries = smoothed(x)
        let (avgPoints, avgStats) = avgSeries.map { SeriesWindow.cut($0, from: x.lowerBound, to: x.upperBound, buckets: buckets) }
            ?? ([], WindowStats())
        let fit = (avgSeries != nil && !showRaw && avgStats.n > 0) ? avgStats : stats
        let y = yWindow ?? SeriesWindow.padded(fit.n > 0 ? fit.min : 0, fit.n > 0 ? fit.max : 1)
        let threshold = SeriesWindow.gapThreshold(series)
        let gaps = SeriesWindow.gaps(series, from: x.lowerBound, to: x.upperBound, threshold: threshold)
        var avgGaps = gaps
        if case .interval(let w) = smoothing { avgGaps = gaps.filter { $0.upperBound - $0.lowerBound > w } }
        let raw = showRaw || avgSeries == nil ? SeriesWindow.segmented(points, gaps: gaps) : []
        let avg = SeriesWindow.segmented(avgPoints, gaps: avgGaps)
        return VStack(alignment: .leading, spacing: 8) {
            header(stats, avg: avgSeries, avgStats: avgStats)
            Picker("Range", selection: Binding(get: { preset }, set: { p in
                preset = p
                xWindow = nil
                yWindow = nil
                cursorT = nil
            })) {
                ForEach(presets) { p in Text(p.label).tag(p) }
            }
            .pickerStyle(.segmented)
            smoothingMenu
            plot(points: raw, avg: avg, gaps: gaps, x: x, y: y)
                .frame(minHeight: 260)
            statsGrid(stats, x: x, gaps: gaps)
            Text("Red: nothing recorded (no sample for over \(Self.duration(threshold))). Pinch sideways: time · up-down: values · drag: pan · hold: read values · double-tap: reset")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: windows

    private var extent: ClosedRange<Double> {
        guard let first = series.t.first, let last = series.t.last else {
            let now = Date().timeIntervalSince1970
            return (now - 60)...now
        }
        return first...Swift.max(last, first + 1)
    }

    private func currentX(now: Double) -> ClosedRange<Double> {
        if let w = xWindow { return w }
        let end = live ? now : extent.upperBound
        if let span = preset.seconds { return (end - span)...end }
        return extent.lowerBound...end
    }

    // MARK: pieces

    private func header(_ stats: WindowStats, avg: TimeSeries?, avgStats: WindowStats) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Text(unit.isEmpty ? "" : "[\(unit)]").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            if let c = cursorT, let i = SeriesWindow.nearest(series, c) {
                let a = avg.flatMap { s in SeriesWindow.nearest(s, c).map { s.v[$0] } }
                Text("\(Self.timeLabel(series.t[i])) · \(Self.num(series.v[i]))" + (a.map { " · avg \(Self.num($0))" } ?? ""))
                    .font(.system(.caption, design: .monospaced))
            } else if let last = stats.last {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Self.num(last)).font(.system(.title3, design: .monospaced))
                    if let a = avgStats.last {
                        Text("avg \(Self.num(a))").font(.system(.caption, design: .monospaced)).foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    /// raw values, a moving average, or the mean per interval
    private var smoothingMenu: some View {
        Menu {
            Picker("Smoothing", selection: $smoothingCode) {
                Text("Raw values only").tag(Smoothing.off.code)
                Section("Moving average (centered)") {
                    ForEach(Smoothing.movingWidths, id: \.self) { w in
                        Text(Smoothing.name(w)).tag(Smoothing.moving(w).code)
                    }
                }
                Section("Average per interval") {
                    ForEach(Smoothing.intervalWidths, id: \.self) { w in
                        Text(Smoothing.name(w)).tag(Smoothing.interval(w).code)
                    }
                }
            }
            if smoothing != .off {
                Toggle("Show raw values too", isOn: $showRaw)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "waveform.path")
                Text(smoothing.label)
                if smoothing != .off && showRaw { Text("+ raw").foregroundStyle(.secondary) }
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .font(.caption)
        }
    }

    private func plot(points: [ProbePoint], avg: [ProbePoint], gaps: [ClosedRange<Double>],
                      x: ClosedRange<Double>, y: ClosedRange<Double>) -> some View {
        let smoothingOn = smoothing != .off
        let rawColor: Color = smoothingOn ? Color.secondary.opacity(0.45) : Color.accentColor
        let avgDots: Bool
        if case .interval = smoothing { avgDots = avg.count < 200 } else { avgDots = false }
        let xDates = Date(timeIntervalSince1970: x.lowerBound)...Date(timeIntervalSince1970: x.upperBound)
        let span = x.upperBound - x.lowerBound
        let format = Self.axisFormat(span: span)
        let (xMajor, xMinor) = ChartGrid.time(from: x.lowerBound, to: x.upperBound)
        let (yMajor, yMinor) = ChartGrid.values(from: y.lowerBound, to: y.upperBound)
        let gapMarks = gaps.enumerated().map { (i, g) in GapMark(id: i, from: g.lowerBound, to: g.upperBound, labeled: (g.upperBound - g.lowerBound) > span * 0.12) }
        let cursor: ProbePoint? = cursorT.flatMap { c in
            SeriesWindow.nearest(series, c).map { ProbePoint(id: -1, t: Date(timeIntervalSince1970: series.t[$0]), v: series.v[$0]) }
        }
        return Chart {
            ForEach(gapMarks) { g in
                RectangleMark(xStart: .value("Gap start", Date(timeIntervalSince1970: g.from)),
                              xEnd: .value("Gap end", Date(timeIntervalSince1970: g.to)))
                    .foregroundStyle(Color.red.opacity(0.16))
                    .annotation(position: .overlay, alignment: .top) {
                        if g.labeled {
                            Text("no data").font(.caption2.weight(.semibold)).foregroundStyle(.red).padding(.top, 3)
                        }
                    }
            }
            ForEach(points) { p in
                LineMark(x: .value("Time", p.t), y: .value("Value", p.v), series: .value("Line", "raw\(p.seg)"))
                    .lineStyle(StrokeStyle(lineWidth: 1.1))
                    .foregroundStyle(rawColor)
            }
            if points.count < 120 {
                ForEach(points) { p in
                    PointMark(x: .value("Time", p.t), y: .value("Value", p.v))
                        .symbolSize(10)
                        .foregroundStyle(rawColor)
                }
            }
            ForEach(avg) { p in
                LineMark(x: .value("Time", p.t), y: .value("Average", p.v), series: .value("Line", "avg\(p.seg)"))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .foregroundStyle(Color.orange)
            }
            if avgDots {
                ForEach(avg) { p in
                    PointMark(x: .value("Time", p.t), y: .value("Average", p.v))
                        .symbolSize(18)
                        .foregroundStyle(Color.orange)
                }
            }
            if let c = cursor {
                RuleMark(x: .value("Cursor", c.t))
                    .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    .foregroundStyle(.secondary)
                RuleMark(y: .value("Cursor value", c.v))
                    .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    .foregroundStyle(.secondary)
                PointMark(x: .value("Time", c.t), y: .value("Value", c.v))
                    .symbolSize(40)
                    .foregroundStyle(.red)
            }
        }
        .chartXScale(domain: xDates)
        .chartYScale(domain: y)
        .chartXAxis {
            AxisMarks(values: xMinor.map { Date(timeIntervalSince1970: $0) }) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.3))
                    .foregroundStyle(Color.secondary.opacity(0.2))
            }
            AxisMarks(values: xMajor.map { Date(timeIntervalSince1970: $0) }) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                AxisTick()
                AxisValueLabel(format: format)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yMinor) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.3))
                    .foregroundStyle(Color.secondary.opacity(0.2))
            }
            AxisMarks(position: .leading, values: yMajor) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                    .foregroundStyle(Color.secondary.opacity(0.5))
                AxisTick()
                AxisValueLabel()
            }
        }
        .chartPlotStyle { area in
            area.border(Color.secondary.opacity(0.35), width: 0.5).clipped()
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                surface(proxy: proxy, geo: geo, x: x, y: y)
            }
        }
    }

    private func statsGrid(_ s: WindowStats, x: ClosedRange<Double>, gaps: [ClosedRange<Double>]) -> some View {
        let span = x.upperBound - x.lowerBound
        let missing = gaps.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        let rate = s.n > 1 && s.lastT > s.firstT ? Double(s.n - 1) / (s.lastT - s.firstT) : 0
        let delta = (s.last ?? 0) - (s.first ?? 0)
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
            GridRow {
                stat("n", "\(s.n)")
                stat("mean", Self.num(s.mean))
                stat("SD", Self.num(s.sd))
            }
            GridRow {
                stat("min", Self.num(s.min))
                stat("max", Self.num(s.max))
                stat("Δ", Self.num(delta))
            }
            GridRow {
                stat("window", Self.duration(span))
                stat("rate", rate > 0 ? String(format: rate >= 1 ? "%.1f Hz" : "%.3f Hz", rate) : "–")
                stat("from", Self.timeLabel(x.lowerBound))
            }
            GridRow {
                stat("gaps", "\(gaps.count)")
                stat("no data", missing > 0 ? Self.duration(missing) : "–")
                stat("coverage", span > 0 ? String(format: "%.1f %%", Swift.max(0, 100 * (1 - missing / span))) : "–")
            }
        }
        .font(.system(.caption, design: .monospaced))
    }

    private func stat(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(value)
        }
    }

    // MARK: gestures

    private func surface(proxy: ChartProxy, geo: GeometryProxy, x: ClosedRange<Double>, y: ClosedRange<Double>) -> some View {
        let plot: CGRect = proxy.plotFrame.map { geo[$0] } ?? CGRect(origin: .zero, size: geo.size)
        return ZoomPanSurface(
            onPinch: { phase, spanX, spanY, startSpanX, startSpanY, center in
                pinch(phase, spanX, spanY, startSpanX, startSpanY, center, plot: plot, x: x, y: y)
            },
            onPan: { phase, translation in
                pan(phase, translation, plot: plot, x: x, y: y)
            },
            onDoubleTap: {
                xWindow = nil
                yWindow = nil
                cursorT = nil
            },
            onScrub: { phase, location in
                if phase == .ended { return }
                let px = Swift.min(Swift.max(location.x - plot.minX, 0), plot.width)
                cursorT = x.lowerBound + Double(px / Swift.max(plot.width, 1)) * (x.upperBound - x.lowerBound)
            })
    }

    private func pinch(_ phase: ZoomPanSurface.Phase, _ spanX: CGFloat, _ spanY: CGFloat, _ startX: CGFloat, _ startY: CGFloat,
                       _ center: CGPoint, plot: CGRect, x: ClosedRange<Double>, y: ClosedRange<Double>) {
        if phase == .began { gestureStart = (x, y) }
        guard let start = gestureStart else { return }
        if phase == .ended { gestureStart = nil; return }
        let fx = Double((center.x - plot.minX) / Swift.max(plot.width, 1)).clampedUnit
        let fy = Double((center.y - plot.minY) / Swift.max(plot.height, 1)).clampedUnit
        // a finger pair that is mostly vertical does not zoom time, and the other way round
        if startX > 40 {
            let scale = Double(spanX / startX)
            let width0 = start.x.upperBound - start.x.lowerBound
            let full = (extent.upperBound - extent.lowerBound) * 1.5 + 60
            let width = Swift.min(Swift.max(width0 / Swift.max(scale, 0.01), 0.2), full)
            let anchor = start.x.lowerBound + fx * width0
            xWindow = (anchor - fx * width)...(anchor + (1 - fx) * width)
        }
        if startY > 40 {
            let scale = Double(spanY / startY)
            let height0 = start.y.upperBound - start.y.lowerBound
            let height = Swift.max(height0 / Swift.max(scale, 0.01), 1e-9)
            let anchor = start.y.upperBound - fy * height0
            yWindow = (anchor - (1 - fy) * height)...(anchor + fy * height)
        }
    }

    private func pan(_ phase: ZoomPanSurface.Phase, _ t: CGSize, plot: CGRect, x: ClosedRange<Double>, y: ClosedRange<Double>) {
        if phase == .began { gestureStart = (x, y) }
        guard let start = gestureStart else { return }
        if phase == .ended { gestureStart = nil; return }
        let width = start.x.upperBound - start.x.lowerBound
        let dx = -Double(t.width / Swift.max(plot.width, 1)) * width
        xWindow = (start.x.lowerBound + dx)...(start.x.upperBound + dx)
        if yWindow != nil {
            let height = start.y.upperBound - start.y.lowerBound
            let dy = Double(t.height / Swift.max(plot.height, 1)) * height
            yWindow = (start.y.lowerBound + dy)...(start.y.upperBound + dy)
        }
    }

    // MARK: formatting

    static func num(_ v: Double) -> String {
        guard v.isFinite else { return "–" }
        let a = abs(v)
        if a == 0 { return "0" }
        if a >= 100_000 || a < 0.001 { return String(format: "%.3e", v) }
        if a >= 100 { return String(format: "%.1f", v) }
        if a >= 1 { return String(format: "%.3f", v) }
        return String(format: "%.4f", v)
    }

    static func timeLabel(_ t: Double) -> String {
        let d = Date(timeIntervalSince1970: t)
        return d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }

    static func duration(_ s: Double) -> String {
        if s < 120 { return String(format: "%.1f s", s) }
        if s < 7200 { return String(format: "%.1f min", s / 60) }
        if s < 172_800 { return String(format: "%.1f h", s / 3600) }
        return String(format: "%.1f d", s / 86400)
    }

    static func axisFormat(span: Double) -> Date.FormatStyle {
        if span < 180 { return .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits) }
        if span < 2 * 86400 { return .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits) }
        return .dateTime.day().month(.abbreviated).hour(.twoDigits(amPM: .omitted))
    }
}

/// The time windows a chart offers.
struct ChartPreset: Identifiable, Hashable {
    let label: String
    let seconds: Double?
    var id: String { label }

    static let all = ChartPreset(label: "All", seconds: nil)
    static let recorded: [ChartPreset] = [
        ChartPreset(label: "1m", seconds: 60), ChartPreset(label: "10m", seconds: 600),
        ChartPreset(label: "1h", seconds: 3600), ChartPreset(label: "6h", seconds: 21_600),
        ChartPreset(label: "24h", seconds: 86_400), .all
    ]
    static let liveWithHistory: [ChartPreset] = [
        ChartPreset(label: "1m", seconds: 60), ChartPreset(label: "15m", seconds: 900),
        ChartPreset(label: "1h", seconds: 3600), ChartPreset(label: "6h", seconds: 21_600),
        ChartPreset(label: "24h", seconds: 86_400), .all
    ]
    static let live: [ChartPreset] = [
        ChartPreset(label: "1m", seconds: 60), ChartPreset(label: "5m", seconds: 300),
        ChartPreset(label: "15m", seconds: 900), ChartPreset(label: "1h", seconds: 3600), .all
    ]
}

/// A stretch with nothing recorded, as drawn.
struct GapMark: Identifiable {
    let id: Int
    let from: Double
    let to: Double
    let labeled: Bool
}

/// The raster: major lines (labeled) and minor lines between them, at round values and on the local clock.
enum ChartGrid {
    static let ladder: [Double] = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200,
                                      10_800, 21_600, 43_200, 86_400, 172_800, 604_800]

    /// (major, minor) step in seconds: about 4-5 major lines, 3-7 minor ones in each
    static func timeSteps(span: Double) -> (Double, Double) {
        let major = ladder.first { $0 >= span / 5 } ?? (604_800 * (span / 5 / 604_800).rounded(.up))
        let minor = ladder.last { m in
            guard m <= major / 3 else { return false }
            let k = major / m
            return abs(k - k.rounded()) < 1e-6
        } ?? major / 5
        return (major, minor)
    }

    static func time(from a: Double, to b: Double,
                     utcOffset: Double = Double(TimeZone.current.secondsFromGMT())) -> (major: [Double], minor: [Double]) {
        guard b > a else { return ([], []) }
        let (major, minor) = timeSteps(span: b - a)
        return (ticks(from: a, to: b, step: major, offset: utcOffset), ticks(from: a, to: b, step: minor, offset: utcOffset))
    }

    /// (major, minor) step for values: 1, 2 or 5 x 10^k, about 5 major lines
    static func valueSteps(span: Double) -> (Double, Double) {
        guard span > 0, span.isFinite else { return (1, 0.2) }
        let raw = span / 5
        let p = pow(10, floor(log10(raw)))
        let m = raw / p
        let mant: Double = m <= 1 ? 1 : (m <= 2 ? 2 : (m <= 5 ? 5 : 10))
        let major = mant * p
        return (major, mant == 2 ? major / 4 : major / 5)
    }

    static func values(from a: Double, to b: Double) -> (major: [Double], minor: [Double]) {
        guard b > a else { return ([], []) }
        let (major, minor) = valueSteps(span: b - a)
        return (ticks(from: a, to: b, step: major, offset: 0), ticks(from: a, to: b, step: minor, offset: 0))
    }

    /// multiples of `step` (shifted by `offset`) inside [a, b], at most 400
    static func ticks(from a: Double, to b: Double, step: Double, offset: Double) -> [Double] {
        guard step > 0, b > a, (b - a) / step < 400 else { return [] }
        var out: [Double] = []
        var k = ((a + offset) / step).rounded(.up)
        while true {
            let v = k * step - offset
            if v > b + step * 1e-9 { break }
            out.append(abs(v) < step * 1e-9 ? 0 : v)
            k += 1
        }
        return out
    }
}

/// How a chart smooths: not at all, a centered moving average, or the mean per interval (all widths in seconds).
enum Smoothing: Hashable {
    case off
    case moving(Double)
    case interval(Double)

    static let movingWidths: [Double] = [5, 30, 60, 300, 900, 3600]
    static let intervalWidths: [Double] = [60, 300, 900, 3600, 86_400]

    /// stored as "off", "ma:60", "iv:300"
    init(code: String) {
        let parts = code.split(separator: ":").map(String.init)
        let w = parts.count == 2 ? Double(parts[1]) ?? 0 : 0
        if w > 0 && parts[0] == "ma" {
            self = .moving(w)
        } else if w > 0 && parts[0] == "iv" {
            self = .interval(w)
        } else {
            self = .off
        }
    }

    var code: String {
        switch self {
        case .off: return "off"
        case .moving(let w): return "ma:\(Int(w))"
        case .interval(let w): return "iv:\(Int(w))"
        }
    }

    var label: String {
        switch self {
        case .off: return "Raw"
        case .moving(let w): return "Moving avg \(Self.name(w))"
        case .interval(let w): return "Avg per \(Self.name(w))"
        }
    }

    static func name(_ s: Double) -> String {
        if s >= 86_400 { return "\(Int(s / 86_400)) d" }
        if s >= 3600 { return "\(Int(s / 3600)) h" }
        if s >= 60 { return "\(Int(s / 60)) min" }
        return "\(Int(s)) s"
    }
}

private extension Double {
    var clampedUnit: Double { Swift.min(Swift.max(self, 0), 1) }
}

/// UIKit gestures over the chart: a real two-finger pinch with its horizontal and vertical spread apart, a
/// one-finger pan, a double tap, and press-and-hold scrubbing.
struct ZoomPanSurface: UIViewRepresentable {
    enum Phase { case began, changed, ended }

    var onPinch: (Phase, CGFloat, CGFloat, CGFloat, CGFloat, CGPoint) -> Void
    var onPan: (Phase, CGSize) -> Void
    var onDoubleTap: () -> Void
    var onScrub: (Phase, CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let c = context.coordinator
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let hold = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = 12
        pan.require(toFail: hold)
        for g in [pinch, pan, double, hold] as [UIGestureRecognizer] {
            g.delegate = c
            v.addGestureRecognizer(g)
        }
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ZoomPanSurface
        private var startSpan = CGSize.zero

        init(_ parent: ZoomPanSurface) { self.parent = parent }

        private static func phase(_ s: UIGestureRecognizer.State) -> Phase? {
            switch s {
            case .began: return .began
            case .changed: return .changed
            case .ended, .cancelled, .failed: return .ended
            default: return nil
            }
        }

        private func spread(_ g: UIGestureRecognizer) -> (CGSize, CGPoint)? {
            guard g.numberOfTouches >= 2, let v = g.view else { return nil }
            let a = g.location(ofTouch: 0, in: v), b = g.location(ofTouch: 1, in: v)
            return (CGSize(width: abs(a.x - b.x), height: abs(a.y - b.y)), CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard let p = Self.phase(g.state) else { return }
            if p == .ended {
                parent.onPinch(.ended, 0, 0, 0, 0, .zero)
                return
            }
            guard let (span, center) = spread(g) else { return }
            if p == .began { startSpan = span }
            parent.onPinch(p, span.width, span.height, startSpan.width, startSpan.height, center)
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let p = Self.phase(g.state) else { return }
            parent.onPan(p, CGSize(width: g.translation(in: g.view).x, height: g.translation(in: g.view).y))
        }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            if g.state == .ended { parent.onDoubleTap() }
        }

        @objc func hold(_ g: UILongPressGestureRecognizer) {
            guard let p = Self.phase(g.state) else { return }
            parent.onScrub(p, g.location(in: g.view))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }
    }
}
