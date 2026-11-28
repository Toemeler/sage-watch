import SwiftUI
import CoreMotion
import WatchConnectivity

/// The whole watch screen: one dot per data source, green while it delivers, red when it does not.
/// The probe itself runs in the background all the time.
struct SensorGrid: View {
    @ObservedObject private var probe = DataProbe.shared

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

    private let columns: [GridItem] = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(Self.dots) { dot in
                        cell(dot, ok: working(dot, now: tl.date))
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func cell(_ dot: Dot, ok: Bool) -> some View {
        VStack(spacing: 2) {
            Circle()
                .fill(ok ? Color.green : Color.red)
                .frame(width: 14, height: 14)
            Text(dot.id)
                .font(.system(size: 9))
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
