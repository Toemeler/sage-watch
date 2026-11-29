import Foundation
import WatchConnectivity
import WatchKit

/// Switches the WiZ lamps from a gesture, through the iPhone. Never silent: a tap when the gesture is seen, then
/// "rising" when the lamps confirmed on, "falling" when off, or a failure buzz when they could not be switched
/// within 10 s. The same request is sent again until the iPhone answers; the iPhone switches once per request.
final class LampSwitch: ObservableObject {
    static let shared = LampSwitch()

    /// the newest result, for the watch screen
    @Published private(set) var result: String?
    @Published private(set) var resultAt: Date?
    @Published private(set) var resultOK = true

    /// how long one switch keeps trying
    static let patience: TimeInterval = 10

    private var current: String?          // the request still waiting for its answer (main thread)
    private var deadline = Date()
    private var reason = ""

    /// main thread
    func toggle(from kind: GestureKind) {
        let id = UUID().uuidString
        current = id
        deadline = Date().addingTimeInterval(Self.patience)
        reason = kind.rawValue
        result = "Lamp…"
        resultAt = Date()
        resultOK = true
        DataProbe.shared.log("lamp", "asked by \(kind.rawValue)")
        attempt(id, tries: 1)
    }

    private func attempt(_ id: String, tries: Int) {
        guard current == id else { return }
        guard WCSession.isSupported() else { return fail(id, "no WatchConnectivity") }
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else {
            return retry(id, tries: tries, after: 0.4, why: "iPhone not reachable")
        }
        let message: [String: Any] = [LampLink.commandKey: LampLink.toggle, LampLink.idKey: id, LampLink.reasonKey: reason]
        s.sendMessage(message, replyHandler: { reply in
            DispatchQueue.main.async { self.finish(id, reply, tries: tries) }
        }, errorHandler: { error in
            DispatchQueue.main.async { self.retry(id, tries: tries, after: 0.5, why: error.localizedDescription) }
        })
    }

    private func retry(_ id: String, tries: Int, after delay: TimeInterval, why: String) {
        guard current == id else { return }
        guard Date().addingTimeInterval(delay) < deadline else { return fail(id, why) }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.attempt(id, tries: tries + 1) }
    }

    private func finish(_ id: String, _ reply: [String: Any], tries: Int) {
        guard current == id else { return }             // a late second answer to the same request
        guard reply[LampLink.okKey] as? Bool == true else {
            // the iPhone answered but could not reach the bulbs: it already tried hard, but try again while there is time
            let why = reply[LampLink.errorKey] as? String ?? "no answer from the lamps"
            if Date().addingTimeInterval(1.5) < deadline {
                // a new id: the iPhone must really try again, not repeat its cached answer
                let next = UUID().uuidString
                current = next
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.attempt(next, tries: tries + 1) }
                result = "Lamp: retrying"
                resultAt = Date()
                return
            }
            return fail(id, why)
        }
        current = nil
        let on = reply[LampLink.onKey] as? Bool ?? false
        let count = reply[LampLink.countKey] as? Int ?? 0
        let total = reply[LampLink.totalKey] as? Int ?? 0
        WKInterfaceDevice.current().play(on ? .directionUp : .directionDown)
        result = on ? "Lamp on" : "Lamp off"
        if count < total { result! += " (\(count)/\(total))" }
        resultAt = Date()
        resultOK = true
        DataProbe.shared.log("lamp", "\(on ? "on" : "off") \(count)/\(total) after \(tries) tries, iPhone \(reply[LampLink.msKey] as? Int ?? 0) ms")
    }

    private func fail(_ id: String, _ why: String) {
        guard current == id else { return }
        current = nil
        WKInterfaceDevice.current().play(.failure)
        result = "Lamp failed"
        resultAt = Date()
        resultOK = false
        DataProbe.shared.log("lamp", "failed: \(why)")
    }
}
