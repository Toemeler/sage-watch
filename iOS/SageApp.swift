import SwiftUI
import UIKit

/// Data lab (test build): the iPhone app is only the watch probe's data.
@main
struct SageApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ProbeView()
                .preferredColorScheme(.dark)
                .tint(Theme.sage)
                // asks for Local Network access once, while the app is open: the lamp switch needs it in the background
                .task { _ = await Lamp.status() }
                // live values from the watch only while this app is in front (pingLive checks that)
                .task {
                    while !Task.isCancelled {
                        ProbeStore.shared.pingLive()
                        try? await Task.sleep(for: .seconds(ProbeLink.livePing))
                    }
                }
                // a SmartThings sign-in the PC put into Documents goes on to the watch
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    GestureLab.shared.pushLamp()
                    ProbeStore.shared.pingLive()
                    Receiver.shared.reloadIfStale()
                }
        }
    }
}

/// plain colours for the data screens
enum Theme {
    static let ivory = Color.primary
    static let muted = Color.secondary
    static let sage = Color.green
}
