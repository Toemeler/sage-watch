import WatchConnectivity
import WatchKit

/// The battery log of the watch: what `FlowRecorder` writes, with the values of this watch, and the way to the iPhone app.
/// It stays on the watch and the iPhone of the user. Main thread only.
final class FlowLogger: NSObject {
    static let shared = FlowLogger()

    var pictures: () -> Int = { 0 }

    private let file = FlowLogFile(url: FlowLogFile.place("flow-log.csv"), limit: 1_000_000)
    private lazy var recorder = FlowRecorder(file: file, build: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0,
                                             clock: { FlowMeter.clock }, read: { [unowned self] in self.reading })
    private var running = false

    func begin() {
        guard !running else { return }
        running = true
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
        _ = recorder
        FlowSession.shared.checked = { [recorder] in recorder.check() }
        assert(["session:didReceiveMessage:", "session:didFinishFileTransfer:error:"].allSatisfy { FlowWatchLink.shared.responds(to: NSSelectorFromString($0)) },
               "the system does not find the log's part of the connection")
    }

    func seen(dimmed: Bool, hidden: Bool) {
        begin()
        recorder.seen(dimmed: dimmed, hidden: hidden)
        // not earlier: what the iPhone has sent for the light mode needs the face
        FlowWatchLink.shared.wake()
        if !dimmed && !hidden { sendDaily() }
    }

    func minute(dimmed: Bool) { recorder.minute(dimmed: dimmed) }

    private var reading: FlowRecorder.Reading {
        let device = WKInterfaceDevice.current(), state = device.batteryState
        var level: Double? = device.batteryLevel >= 0 ? (Double(device.batteryLevel) * 1000).rounded() / 10 : nil
        #if targetEnvironment(simulator)
        // The simulator has no battery: one percent less every minute, so that a test sees more than the first line. It falls
        // five seconds before the minute changes, so every new minute finds another level.
        level = level ?? 90 - Double(Int((Date().timeIntervalSince1970 + 5) / 60) % 60)
        #endif
        return FlowRecorder.Reading(battery: level, charging: state == .charging || state == .full, processor: FlowMeter.processor,
                                    pictures: pictures(), memory: FlowMeter.memory, workout: FlowSession.shared.running)
    }

    // MARK: to the iPhone

    private enum Saved {
        /// when the last file arrived, and up to which entry it went
        static let sent = "flow.log.sent", until = "flow.log.until"
    }

    /// normally the iPhone app asks; this is for the case that nobody opens it for a while
    private func sendDaily() {
        let d = UserDefaults.standard
        guard Date().timeIntervalSince1970 - d.double(forKey: Saved.sent) > 20 * 3600, WCSession.isSupported(),
              WCSession.default.activationState == .activated, WCSession.default.isCompanionAppInstalled,
              WCSession.default.outstandingFileTransfers.isEmpty else { return }
        send(from: d.integer(forKey: Saved.until))
    }

    /// everything from this second on; what the iPhone already has does no harm there
    private func send(from time: Int) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        DispatchQueue.global(qos: .utility).async { [file] in
            let entries = file.entries().filter { $0.time >= time }
            guard let last = entries.last else { return }
            let copy = URL.cachesDirectory.appending(path: "flow-log-\(UUID().uuidString).csv")
            guard (try? FlowLogFile.text(entries).write(to: copy)) != nil else { return }
            session.outstandingFileTransfers.forEach { $0.cancel() }
            session.transferFile(copy, metadata: [Saved.until: last.time])
        }
    }

    /// from the iPhone; everything else that comes this way is for the light mode
    func asked(_ message: [String: Any]) {
        guard let time = message[FlowLogLink.from] as? Int else { return }
        DispatchQueue.main.async { self.send(from: time) }
    }

    func sent(_ transfer: WCSessionFileTransfer, _ error: Error?) {
        guard let until = transfer.file.metadata?[Saved.until] as? Int else { return }
        try? FileManager.default.removeItem(at: transfer.file.fileURL)
        guard error == nil else { return }
        UserDefaults.standard.set(until, forKey: Saved.until)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Saved.sent)
    }
}

/// The log's part of the only connection an app can have; the rest is in FlowPhoneWay.swift. Called on a queue of the system.
extension FlowWatchLink {
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { FlowLogger.shared.asked(message) }
    func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) { FlowLogger.shared.sent(transfer, error) }
}
