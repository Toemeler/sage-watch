import WatchConnectivity

/// The iPhone's end of the connection to the watch. An app can have only one.
final class FlowPhoneLink: NSObject {
    static let shared = FlowPhoneLink()

    func begin() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// The key to the switch, once: the system keeps it until the watch has it, also if the watch is not near.
    func hand(over key: SwitchKey) {
        guard WCSession.isSupported(), let data = SwitchStore.pack(key) else { return }
        WCSession.default.transferUserInfo([LampLink.key: data])
    }

    /// the lights to pick from; only the newest counts
    func offer(_ presets: [LampPreset]) {
        guard WCSession.isSupported(), let data = try? JSONEncoder().encode(presets) else { return }
        try? WCSession.default.updateApplicationContext([LampLink.presets: data])
    }
}

/// called on a queue of the system
extension FlowPhoneLink: WCSessionDelegate {
    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { FlowInbox.shared.ready() }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    /// another watch
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    /// The lamp: the watch asks and waits for the answer.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task {
            var answer = await FlowBulb.mine.answer(message)
            if message[LampLink.needsKey] != nil, let key = SwitchStore.shared.key { answer[LampLink.key] = SwitchStore.pack(key) }
            replyHandler(answer)
        }
    }
}
