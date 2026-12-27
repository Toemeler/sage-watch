import Foundation
import WatchConnectivity

/// Collects the battery log of the watch on the iPhone. It goes nowhere from here unless the user shares the file.
final class FlowInbox: NSObject, ObservableObject {
    static let shared = FlowInbox()

    @Published private(set) var summary: FlowSummary?
    let file = FlowLogFile(url: FlowLogFile.place("Sage-Flow-Akku.csv"), limit: 4_000_000)

    private let work = DispatchQueue(label: "flow.inbox", qos: .userInitiated)
    /// asked before the connection was ready
    private var waiting = false

    /// also when the system starts the app in the background because a file has arrived
    func begin() {
        work.async { self.show(self.file.entries()) }
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// The app was opened: asks the watch for everything that is not here yet. Main thread.
    func ask() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        waiting = session.activationState != .activated
        guard !waiting, session.isPaired, session.isWatchAppInstalled else { return }
        work.async {
            let from = self.file.entries().last?.time ?? 0
            // stays there until Sage Flow runs on the watch
            let later = { _ = try? session.updateApplicationContext(["from": from, "asked": Date().timeIntervalSince1970]) }
            if session.isReachable {
                session.sendMessage(["from": from], replyHandler: nil) { _ in later() }
            } else {
                later()
            }
        }
    }

    private func show(_ entries: [FlowEntry]) {
        let s = entries.isEmpty ? nil : FlowSummary(entries, days: FlowBattery.days)
        DispatchQueue.main.async { self.summary = s }
    }
}

/// called on a queue of the system
extension FlowInbox: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { if self.waiting, state == .activated { self.ask() } }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    /// another watch
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceive received: WCSessionFile) {
        // the file is gone as soon as this function ends
        guard let data = try? Data(contentsOf: received.fileURL) else { return }
        work.async { self.show(self.file.merge(FlowLogFile.parse(data))) }
    }
}
