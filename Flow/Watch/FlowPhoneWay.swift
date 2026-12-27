import WatchConnectivity

/// To the lamp through the iPhone: watchOS does not let an app on the watch talk to the lamp itself. The iPhone may lie in
/// another room, locked; the same Wi-Fi is enough, and the system starts Sage Flow there by itself.
struct FlowPhoneWay: LampWay {
    func read(until: Date) async throws -> LampReport { try LampLink.report(await ask(LampLink.read, until)) }
    func send(_ command: LampCommand, until: Date) async throws -> LampReport { try LampLink.report(await ask(LampLink.set, until, LampLink.pack(command))) }

    private func ask(_ what: String, _ until: Date, _ more: [String: Any] = [:]) async throws -> [String: Any] {
        guard await FlowWatchLink.shared.ready() else { throw LampFault.noPhone }
        var message = more
        message[LampLink.ask] = what
        message[LampLink.until] = until.timeIntervalSince1970 - LampLink.margin
        // this way is only used when the switch is not set up here, or did not answer
        message[LampLink.needsKey] = true
        let answer: [String: Any] = try await withCheckedThrowingContinuation { next in
            let answer = FirstAnswer(next)
            WCSession.default.sendMessage(message, replyHandler: { answer.give(.success($0)) }, errorHandler: { _ in answer.give(.failure(LampFault.noPhone)) })
            DispatchQueue.global().asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow)) { answer.give(.failure(LampFault.noPhone)) }
        }
        if let key = SwitchStore.unpack(answer[LampLink.key]) { SwitchStore.shared.keep(key) }
        return answer
    }
}

/// the first one counts: reply, error or the end of the patience
private final class FirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var next: CheckedContinuation<[String: Any], Error>?

    init(_ next: CheckedContinuation<[String: Any], Error>) { self.next = next }

    func give(_ result: Result<[String: Any], Error>) {
        lock.lock()
        let n = next
        next = nil
        lock.unlock()
        n?.resume(with: result)
    }
}

/// The watch's end of the connection; an app can have only one. It wakes when the face appears, because the iPhone app may ask
/// for the battery log. The lamp is still left alone until the light mode opens.
final class FlowWatchLink: NSObject, WCSessionDelegate {
    static let shared = FlowWatchLink()
    /// the lights the user has picked on the iPhone
    var picked: @MainActor ([LampPreset]) -> Void = { _ in }

    func wake() {
        guard WCSession.isSupported(), WCSession.default.delegate == nil else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func ready() async -> Bool {
        guard WCSession.isSupported() else { return false }
        wake()
        let session = WCSession.default
        // right after waking it, the iPhone is only found after a moment
        for _ in 0..<15 {
            if session.activationState == .activated, session.isReachable { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    private func take(_ d: [String: Any]) {
        FlowLogger.shared.asked(d)
        if let key = SwitchStore.unpack(d[LampLink.key]) { SwitchStore.shared.keep(key) }
        if let data = d[LampLink.presets] as? Data, let p = try? JSONDecoder().decode([LampPreset].self, from: data), LampPreset.number.contains(p.count) {
            Task { @MainActor in self.picked(p) }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        if state == .activated { take(session.receivedApplicationContext) }
    }
    func session(_ session: WCSession, didReceiveUserInfo d: [String: Any]) { take(d) }
    func session(_ session: WCSession, didReceiveApplicationContext d: [String: Any]) { take(d) }
}
