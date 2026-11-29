import SwiftUI
import WatchConnectivity

/// Wake up: how many sleep cycles, the latest wake, the light moment window, the sunrise. Saved here and sent to
/// the watch (application context), which does the waking.
struct WakeView: View {
    @State private var plan = WakePlan.saved
    @State private var note: String?

    var body: some View {
        Form {
            Section {
                Toggle("Wake me up every night", isOn: $plan.enabled)
            } footer: {
                Text(summary)
            }
            Section("Sleep") {
                Stepper("\(plan.cycles) sleep cycles", value: $plan.cycles, in: 2...6)
                Picker("Cycle length", selection: cycleBinding) {
                    Text("From my nights").tag(0.0)
                    ForEach([80.0, 90.0, 100.0, 110.0, 120.0], id: \.self) { m in Text("\(Int(m)) min").tag(m) }
                }
                DatePicker("Latest wake", selection: latestBinding, displayedComponents: .hourAndMinute)
            }
            Section {
                Stepper("Light moment: \(Int(plan.window)) min before", value: $plan.window, in: 10...45, step: 5)
                Stepper("Sunrise: \(plan.sunrise == 0 ? "off" : "\(Int(plan.sunrise)) min")", value: $plan.sunrise, in: 0...60, step: 5)
                Toggle("Vibrate", isOn: $plan.vibrate)
                Stepper("Vibrates for \(Int(plan.ringMinutes)) min", value: $plan.ringMinutes, in: 1...10)
            } header: {
                Text("Waking")
            } footer: {
                Text("In the light-moment window the watch wakes you at the end of a cycle (you stir, or your heart rate rises), at the planned time at the latest. The lamp (Tom) brightens from warm and dim to bright over the sunrise and is full at the planned wake; if the alarm goes off earlier it goes to full at once. Stop: the Stop button, double tap, or a hard shake.")
            }
            Section {
                Button("Test: the morning in one minute") { send([WakeLink.testKey: 60.0], "Watch: sunrise for 60 s, then the alarm (30 s).") }
                Button("Stop the alarm", role: .destructive) { send([WakeLink.stopKey: true], "Stop sent.") }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("The watch app must be running (it runs all night for the probe).")
            }
        }
        .navigationTitle("Wake up")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: plan) { _, p in
            WakePlan.saved = p
            GestureLab.shared.pushLamp()
        }
    }

    private var summary: String {
        guard plan.enabled else { return "Off: no alarm, no sunrise." }
        let cycle = plan.cycleMinutes ?? WakePlan.defaultCycle
        let total = Int(Double(plan.cycles) * cycle)
        let length = plan.cycleMinutes == nil ? "your usual cycle (about \(Int(cycle)) min until the watch has learned it)" : "\(Int(cycle)) min"
        return "\(plan.cycles) cycles × \(length) ≈ \(total / 60) h \(String(format: "%02d", total % 60)) after you fall asleep, \(Self.clock(plan.latest)) at the latest. Falling asleep at 23:30 means waking around \(Self.clock(min(23.5 * 60 + Double(total), 24 * 60 + plan.latest)))."
    }

    private var cycleBinding: Binding<Double> {
        Binding(get: { plan.cycleMinutes ?? 0 }, set: { plan.cycleMinutes = $0 == 0 ? nil : $0 })
    }

    private var latestBinding: Binding<Date> {
        Binding(get: {
            Calendar.current.startOfDay(for: Date()).addingTimeInterval(plan.latest * 60)
        }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            plan.latest = Double((c.hour ?? 6) * 60 + (c.minute ?? 30))
        })
    }

    private func send(_ message: [String: Any], _ ok: String) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            note = "The watch is not reachable: open Sage on the watch."
            return
        }
        WCSession.default.sendMessage(message, replyHandler: nil) { error in
            DispatchQueue.main.async { note = "Not sent: \(error.localizedDescription)" }
        }
        note = ok
    }

    static func clock(_ minutes: Double) -> String {
        String(format: "%02d:%02d", Int(minutes) / 60 % 24, Int(minutes) % 60)
    }
}
