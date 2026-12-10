import SwiftUI
import WatchKit
import CoreMotion
import WatchConnectivity

/// The whole watch screen: one dot per data source, green while it delivers, red when it does not.
/// The probe itself runs in the background all the time.
struct SensorGrid: View {
    @ObservedObject private var probe = DataProbe.shared
    @ObservedObject private var lamp = LampSwitch.shared
    @ObservedObject private var wake = WakeAlarm.shared
    @ObservedObject private var place = PlaceWatch.shared

    /// one source on the grid. `window`: how recent its last data must be (s); nil = any data since the probe started
    struct Dot: Identifiable {
        let id: String
        let key: String
        let window: Double?
    }

    static let dots: [Dot] = [
        Dot(id: "Motion", key: ProbeFormat.motion, window: 5),
        Dot(id: "Heart", key: "heart", window: 120),
        Dot(id: "Baro", key: ProbeFormat.pressure, window: 120),
        // a fix every 1-3 minutes (DataProbe.locationEvery)
        Dot(id: "GPS", key: ProbeFormat.location, window: 420),
        Dot(id: "Steps", key: ProbeFormat.steps, window: nil),
        Dot(id: "Activ", key: ProbeFormat.activity, window: nil),
        Dot(id: "Health", key: ProbeFormat.health, window: nil),
        Dot(id: "HRV", key: "hk.HeartRateVariabilitySDNN", window: nil),
        Dot(id: "Beats", key: ProbeFormat.beats, window: nil),
        Dot(id: "Breath", key: "hk.RespiratoryRate", window: nil),
        Dot(id: "Sleep", key: "hk.SleepAnalysis", window: nil),
        Dot(id: "Status", key: ProbeFormat.device, window: 75),
        Dot(id: "Backup", key: "recorder", window: nil),
        Dot(id: "Workout", key: "session", window: nil),
        Dot(id: "iPhone", key: "iphone", window: nil)
    ]

    private let perRow = 5

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            GeometryReader { geo in
                let h = geo.size.height
                if wake.ringing {
                    StopButton(now: tl.date)
                        .frame(width: geo.size.width, height: h)
                } else if MorningTodo.isActive(tl.date) {
                    MorningTodoView(now: tl.date)
                        .frame(width: geo.size.width, height: h)
                } else {
                    VStack(spacing: h * 0.035) {
                        header(tl.date)
                            .frame(height: h * 0.2)
                        LampButton()
                            .frame(height: h * 0.24)
                        // the dots: a smaller square, centred
                        let side = min(geo.size.width * 0.8, h * 0.47)
                        grid(tl.date)
                            .frame(width: side, height: side)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: geo.size.width, height: h)
                }
            }
        }
        // the system time in the top-right corner is hidden: the app shows its own, larger clock
        // (underscored but public SwiftUI API, watchOS 6+)
        ._statusBarHidden(true)
    }

    /// the time and the battery, filling the top
    private func header(_ now: Date) -> some View {
        let device = WKInterfaceDevice.current()
        device.isBatteryMonitoringEnabled = true
        let level: Float = device.batteryLevel
        let percent: String = level >= 0 ? "\(Int((level * 100).rounded())) %" : "– %"
        let charging: Bool = device.batteryState == .charging || device.batteryState == .full
        return HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(now.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 60, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                // where you are (learned by the watch): "🏠 Home · 2 h 10", "🚶 → Work 1.2 km"
                if !place.status.isEmpty {
                    Text(place.status)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 0) {
                Text(charging ? "⚡︎\(percent)" : percent)
                    .font(.system(size: 22, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(level >= 0 && level < 0.2 && !charging ? Color.red : Color.secondary)
                if !wake.status.isEmpty {
                    Text(wake.status)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    /// every source as a dot, rows spread evenly over the rest of the screen
    private func grid(_ now: Date) -> some View {
        let rows = stride(from: 0, to: Self.dots.count, by: perRow).map { Array(Self.dots[$0..<min($0 + perRow, Self.dots.count)]) }
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(rows[r]) { dot in
                        cell(dot, ok: working(dot, now: now))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ForEach(0..<(perRow - rows[r].count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private func cell(_ dot: Dot, ok: Bool) -> some View {
        VStack(spacing: 1) {
            Circle()
                .fill(ok ? Color.green : Color.red)
                .frame(width: 8, height: 8)
            Text(dot.id)
                .font(.system(size: 8))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel(Text("\(dot.id) \(ok ? "working" : "not working")"))
    }

    private func working(_ dot: Dot, now: Date) -> Bool {
        switch dot.key {
        case "session":
            return probe.sessionRunning
        case "recorder":
            // the system's background accelerometer log that fills gaps
            return CMSensorRecorder.isAccelerometerRecordingAvailable() && CMSensorRecorder.authorizationStatus() == .authorized
        case "iphone":
            return WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable
        case ProbeFormat.motion:
            // asleep, the accelerometer alone stands in for device motion
            let last = max(probe.lastSeen[ProbeFormat.motion] ?? 0, probe.lastSeen[ProbeFormat.accel] ?? 0)
            return now.timeIntervalSince1970 - last <= (dot.window ?? 5)
        case ProbeFormat.pressure, ProbeFormat.location:
            // paused on purpose while you sleep
            if probe.asleep { return true }
            guard let last = probe.lastSeen[dot.key], let window = dot.window else { return false }
            return now.timeIntervalSince1970 - last <= window
        case ProbeFormat.steps:
            // the pedometer only reports while you walk: allowed and available is enough
            if probe.lastSeen[dot.key] != nil { return true }
            return CMPedometer.isStepCountingAvailable() && CMPedometer.authorizationStatus() == .authorized
        default:
            guard let last = probe.lastSeen[dot.key] else { return false }
            guard let window = dot.window else { return true }
            return now.timeIntervalSince1970 - last <= window
        }
    }
}

/// Tom's lamp: one big button (only the watch's own lamp; the others are left alone). Apple's double tap
/// (thumb and index finger, twice) presses it while the app is on screen. Silent; it shows "Tom on / off / failed".
private struct LampButton: View {
    @ObservedObject private var lamp = LampSwitch.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let ip = Lamp.mine[0]
            let name = lamp.names[ip] ?? Lamp.name(ip)
            let news = lamp.resultAt.flatMap { tl.date.timeIntervalSince($0) < 4 ? lamp.result : nil }
            let button = Button {
                lamp.toggle(target: ip, reason: "watch button")
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .font(.system(size: 22, weight: .semibold))
                    Text(news ?? name)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(news != nil && !lamp.resultOK ? Color.red : Color.yellow))
            }
            .buttonStyle(.plain)
            if #available(watchOS 11.0, *) {
                button.handGestureShortcut(.primaryAction)
            } else {
                button
            }
        }
    }
}

/// While the wake-up alarm vibrates: the whole screen is the Stop button (Apple's double tap presses it; a hard
/// shake stops it too). The lamp stays on.
private struct StopButton: View {
    let now: Date

    var body: some View {
        let button = Button {
            WakeAlarm.shared.stop(.button)
        } label: {
            VStack(spacing: 6) {
                Text(now.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                Text("Stop")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Good morning")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .opacity(0.7)
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.orange))
        }
        .buttonStyle(.plain)
        if #available(watchOS 11.0, *) {
            button.handGestureShortcut(.primaryAction)
        } else {
            button
        }
    }
}
