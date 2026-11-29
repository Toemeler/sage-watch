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
                // a SmartThings sign-in the PC put into Documents goes on to the watch
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    GestureLab.shared.pushLamp()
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
