import HealthKit
import SwiftUI
import WatchKit

@main
struct FlowApp: App {
    @WKApplicationDelegateAdaptor(FlowDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { FaceScreen() }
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
