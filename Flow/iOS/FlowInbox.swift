import Foundation
import WatchConnectivity

/// Collects the battery log of the watch on the iPhone. It goes nowhere from here unless the user shares the file.
final class FlowInbox: NSObject, ObservableObject {
    static let shared = FlowInbox()

    @Published private(set) var summary: FlowSummary?
    let file: FlowLogFile

    private let work = DispatchQueue(label: "flow.inbox", qos: .userInitiated)
    /// asked before the connection was ready
    private var waiting = false

    init(file: FlowLogFile = FlowLogFile(url: FlowLogFile.place("Sage-Flow-Akku.csv"), limit: 4_000_000)) { self.file = file }

    func begin() { work.async { self.show(self.file.entries()) } }

    /// the connection stands
    func ready() { DispatchQueue.main.async { if self.waiting { self.ask() } } }

    func take(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        work.async { self.show(self.file.merge(FlowLogFile.parse(data))) }
    }

    /// The app was opened: asks the watch for everything that is not here yet. Main thread.
    func ask() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        waiting = session.activationState != .activated
        guard !waiting, session.isPaired, session.isWatchAppInstalled else { return }
        work.async {
            let from = self.file.entries().last?.time ?? 0
            // Stays there until Sage Flow runs on the watch; only the newest request. Not the application context: that one holds
            // the lights to pick from, and there is only one.
            let later = {
                session.outstandingUserInfoTransfers.filter { $0.userInfo[FlowLogLink.from] != nil }.forEach { $0.cancel() }
                session.transferUserInfo([FlowLogLink.from: from])
            }
            if session.isReachable {
                session.sendMessage([FlowLogLink.from: from], replyHandler: nil) { _ in later() }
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

/// The log's part of the only connection an app can have; the rest is in FlowPhoneLink.swift. Called on a queue of the system.
extension FlowPhoneLink {
    /// the file is gone as soon as this function ends
    func session(_ session: WCSession, didReceive received: WCSessionFile) { FlowInbox.shared.take(received.fileURL) }
}
