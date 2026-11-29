import SwiftUI
import WatchKit
import CoreMotion
import WatchConnectivity

/// The whole watch screen: one dot per data source, green while it delivers, red when it does not.
/// The probe itself runs in the background all the time.
struct SensorGrid: View {
    @ObservedObject private var probe = DataProbe.shared
    @ObservedObject private var lamp = LampSwitch.shared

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
        Dot(id: "Alt", key: ProbeFormat.altitude, window: 120),
        Dot(id: "GPS", key: ProbeFormat.location, window: 300),
        Dot(id: "Comp", key: ProbeFormat.compass, window: 120),
        Dot(id: "Steps", key: ProbeFormat.steps, window: nil),
        Dot(id: "Activ", key: ProbeFormat.activity, window: nil),
        Dot(id: "Health", key: ProbeFormat.health, window: nil),
        Dot(id: "HRV", key: "hk.HeartRateVariabilitySDNN", window: nil),
        Dot(id: "Beats", key: ProbeFormat.beats, window: nil),
        Dot(id: "Breath", key: "hk.RespiratoryRate", window: nil),
        Dot(id: "RestHR", key: "hk.RestingHeartRate", window: nil),
        Dot(id: "Temp", key: "hk.AppleSleepingWristTemperature", window: nil),
        Dot(id: "Sleep", key: "hk.SleepAnalysis", window: nil),
        Dot(id: "Status", key: ProbeFormat.device, window: 30),
        Dot(id: "Backup", key: "recorder", window: nil),
        Dot(id: "Workout", key: "session", window: nil),
        Dot(id: "iPhone", key: "iphone", window: nil)
    ]

    private let columns: [GridItem] = Array(repeating: GridItem(.flexible(), spacing: 2), count: 5)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            ScrollView {
                VStack(spacing: 6) {
                    header(tl.date)
                    gestureRow(tl.date)
                    LampButtons()
                    LazyVGrid(columns: columns, spacing: 5) {
                        ForEach(Self.dots) { dot in
                            cell(dot, ok: working(dot, now: tl.date))
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        // the system time in the top-right corner is hidden: the app shows its own, larger clock
        // (underscored but public SwiftUI API, watchOS 6+)
        ._statusBarHidden(true)
    }

    /// the time and the battery
    private func header(_ now: Date) -> some View {
        let device = WKInterfaceDevice.current()
        device.isBatteryMonitoringEnabled = true
        let level: Float = device.batteryLevel
        let percent: String = level >= 0 ? "\(Int((level * 100).rounded())) %" : "– %"
        let charging: Bool = device.batteryState == .charging || device.batteryState == .full
        return HStack(alignment: .firstTextBaseline) {
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 44, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer()
            Text(charging ? "⚡︎\(percent)" : percent)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(level >= 0 && level < 0.2 && !charging ? Color.red : Color.secondary)
        }
        .padding(.horizontal, 4)
    }

    /// gesture lab: the newest gesture for a few seconds, and the button Apple's double tap presses
    private func gestureRow(_ now: Date) -> some View {
        let recent = probe.lastGesture.flatMap { g in now.timeIntervalSince1970 - g.t < 4 ? g : nil }
        let lampNews = lamp.resultAt.flatMap { now.timeIntervalSince($0) < 5 ? lamp.result : nil }
        return HStack(spacing: 4) {
            if let news = lampNews {
                Text(news)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(lamp.resultOK ? Color.yellow : Color.red)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else if let g = recent {
                Text(g.kind.title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                Text("Gestures: \(probe.gestureCount)")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            DoubleTapButton()
        }
        .padding(.horizontal, 4)
    }

    private func cell(_ dot: Dot, ok: Bool) -> some View {
        VStack(spacing: 1) {
            Circle()
                .fill(ok ? Color.green : Color.red)
                .frame(width: 10, height: 10)
            Text(dot.id)
                .font(.system(size: 8))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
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

/// Pressed by Apple's double tap (thumb and index finger, twice) while the app is on screen.
private struct DoubleTapButton: View {
    var body: some View {
        let button = Button {
            DataProbe.shared.systemDoubleTap()
        } label: {
            Text("2×tap").font(.system(size: 11, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        if #available(watchOS 11.0, *) {
            button.handGestureShortcut(.primaryAction)
        } else {
            button
        }
    }
}

/// Direct control: switch all lamps or one bulb (on when off, else off). Silent; the result shows above.
private struct LampButtons: View {
    @ObservedObject private var lamp = LampSwitch.shared

    var body: some View {
        HStack(spacing: 3) {
            button("All", Lamp.all)
            ForEach(Lamp.bulbs, id: \.self) { ip in
                button(short(lamp.names[ip] ?? Lamp.name(ip), ip), ip)
            }
        }
        .padding(.horizontal, 2)
    }

    private func short(_ name: String, _ ip: String) -> String {
        name.hasPrefix("Lamp ") ? String((Lamp.bulbs.firstIndex(of: ip) ?? 0) + 1) : name
    }

    private func button(_ title: String, _ target: String) -> some View {
        Button {
            lamp.toggle(target: target, reason: "watch button")
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.yellow)
        .controlSize(.mini)
    }
}
