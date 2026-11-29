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
                    LampSwitch.shared.keepFresh()
                }
                // the watch-face complication: sagedata://lamp/toggle?target=all
                .onOpenURL { url in
                    guard url.scheme == "sagedata", url.host == "lamp" else { return }
                    let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "target" })?.value ?? Lamp.all
                    LampSwitch.shared.toggle(target: target, reason: "watch face")
                }
        }
    }
}
