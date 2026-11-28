import SwiftUI

/// Data lab (test build): the probe runs in the background all the time; the screen only shows which sources work.
@main
struct SageWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            SensorGrid()
                .onAppear { DataProbe.shared.start() }
                .onChange(of: phase) { _, p in
                    guard p == .active else { return }
                    DataProbe.shared.start()            // no-op while running
                    Outbox.shared.resendAll()
                }
        }
    }
}
