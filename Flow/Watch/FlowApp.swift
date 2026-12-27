import HealthKit
import SwiftUI
import WatchKit

@main
struct FlowApp: App {
    @WKApplicationDelegateAdaptor(FlowDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            #if FLOW_METER
            FaceScreen().modifier(TestSign()).modifier(SimulatedAlwaysOn())
            #else
            FaceScreen().modifier(SimulatedAlwaysOn())
            #endif
        }
    }
}

/// The watch simulator has no always-on state. For measurements it can be switched on at the start.
private struct SimulatedAlwaysOn: ViewModifier {
    func body(content: Content) -> some View {
        #if targetEnvironment(simulator)
        let shown = content.overlay(alignment: .top) { FlowSmoothText() }
        if UserDefaults.standard.bool(forKey: "flow.alwaysOn") {
            shown.environment(\.isLuminanceReduced, true)
        } else {
            shown
        }
        #else
        content
        #endif
    }
}

final class FlowDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        DispatchQueue.main.async { FlowSession.shared.recover() }
    }

    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        DispatchQueue.main.async { FlowSession.shared.start() }
    }
}
