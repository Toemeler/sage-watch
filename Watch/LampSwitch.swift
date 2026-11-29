import Foundation
import WatchConnectivity
import WatchKit

/// Switches the WiZ lamps from a gesture. Directly from the watch when watchOS lets it reach the bulbs, else
/// through the iPhone. Never silent: a tap when the gesture is seen, then "rising" when the lamps took on, "falling"
/// when off, or a failure buzz when they could not be switched within 8 s. The iPhone request is sent again every
/// second until it is answered (the iPhone switches once per request id).
final class LampSwitch: ObservableObject {
    static let shared = LampSwitch()

    /// the newest result, for the watch screen
    @Published private(set) var result: String?
    @Published private(set) var resultAt: Date?
    @Published private(set) var resultOK = true
    /// the gestures that switch the lamp, set on the iPhone
    @Published private(set) var kinds: Set<GestureKind>
    /// whether the watch reaches the bulbs itself (nil: not tried yet)
    @Published private(set) var direct: Bool?

    static let patience: TimeInterval = 8
    static let resendEvery: TimeInterval = 1
    private static let kindsKey = "lampGestures"

    private var current: String?          // the request still waiting for its answer (main thread)
    private var started = Date()
    private var deadline = Date()
    private var reason = ""
    private var probing = false

    private init() {
        kinds = Set((UserDefaults.standard.stringArray(forKey: Self.kindsKey) ?? []).compactMap(GestureKind.init(rawValue:)))
    }

    /// from the iPhone's application context (main thread)
    func setKinds(_ raw: [String]) {
        let next = Set(raw.compactMap(GestureKind.init(rawValue:)))
        UserDefaults.standard.set(raw, forKey: Self.kindsKey)
        guard next != kinds else { return }
        kinds = next
        DataProbe.shared.lampKindsChanged(next)
        DataProbe.shared.log("lamp", "gestures: \(raw.isEmpty ? "none" : raw.joined(separator: " "))")
        probeDirect()
    }

    /// tries the bulbs from the watch once, quietly (main thread)
    func probeDirect() {
        guard !kinds.isEmpty, direct == nil, !probing else { return }
        probing = true
        Task {
            let s = await Lamp.status()
            await MainActor.run {
                self.probing = false
                self.direct = s.count > 0
                DataProbe.shared.log("lamp", s.count > 0 ? "direct: \(s.count) bulbs answer the watch" : "direct: blocked (\(s.why ?? "no answer")), via iPhone")
            }
        }
    }

    /// main thread
    func toggle(from kind: GestureKind) {
        let id = UUID().uuidString
        current = id
        started = Date()
        deadline = started.addingTimeInterval(Self.patience)
        reason = kind.rawValue
        result = "Lamp…"
        resultAt = Date()
        resultOK = true
        if direct == true {
            Task {
                let reply = await Lamp.toggle()
                await MainActor.run {
                    guard self.current == id else { return }
                    if reply[LampLink.okKey] as? Bool == true {
                        self.finish(id, reply, route: "direct")
                    } else {
                        // the bulbs did not answer the watch this time: through the iPhone, and keep using it
                        self.direct = false
                        DataProbe.shared.log("lamp", "direct failed (\(reply[LampLink.errorKey] as? String ?? "?")), via iPhone")
                        self.viaPhone(id)
                    }
                }
            }
        } else {
            viaPhone(id)
        }
        if direct == nil { probeDirect() }
    }

    // MARK: through the iPhone

    private func viaPhone(_ id: String) {
        send(id)
        watchdog(id)
    }

    /// (re)sends the request; the iPhone answers each id once and repeats that answer for a repeated id
    private func send(_ id: String) {
        guard current == id, WCSession.isSupported() else { return }
        let s = WCSession.default
        guard s.activationState == .activated, s.isReachable else { return }      // the watchdog sends again
        let message: [String: Any] = [LampLink.commandKey: LampLink.toggle, LampLink.idKey: id, LampLink.reasonKey: reason]
        s.sendMessage(message, replyHandler: { reply in
            DispatchQueue.main.async { self.answered(id, reply) }
        }, errorHandler: { _ in })                                                   // the watchdog sends again
    }

    /// every second while unanswered: send again; at the deadline: fail
    private func watchdog(_ id: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resendEvery) {
            guard self.current == id else { return }
            if Date() >= self.deadline { return self.fail(id, "no answer from the iPhone") }
            self.send(id)
            self.watchdog(id)
        }
    }

    private func answered(_ id: String, _ reply: [String: Any]) {
        guard current == id else { return }             // a late second answer to the same request
        guard reply[LampLink.okKey] as? Bool == true else {
            let why = reply[LampLink.errorKey] as? String ?? "no answer from the lamps"
            if Date().addingTimeInterval(1.5) < deadline {
                // a new id: the iPhone must really try again, not repeat its answer
                let next = UUID().uuidString
                current = next
                result = "Lamp: retrying"
                resultAt = Date()
                DataProbe.shared.log("lamp", "iPhone: \(why), again")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.viaPhone(next) }
                return
            }
            return fail(id, why)
        }
        finish(id, reply, route: "iPhone")
    }

    private func finish(_ id: String, _ reply: [String: Any], route: String) {
        current = nil
        let on = reply[LampLink.onKey] as? Bool ?? false
        let count = reply[LampLink.countKey] as? Int ?? 0
        let total = reply[LampLink.totalKey] as? Int ?? 0
        let ms = Lamp.ms(since: started)
        WKInterfaceDevice.current().play(on ? .directionUp : .directionDown)
        result = on ? "Lamp on" : "Lamp off"
        if count < total { result! += " (\(count)/\(total))" }
        resultAt = Date()
        resultOK = true
        DataProbe.shared.log("lamp", "\(on ? "on" : "off") \(count)/\(total) \(route), \(ms) ms (bulbs \(reply[LampLink.msKey] as? Int ?? 0) ms)")
        report(ok: true, on: on, count: count, total: total, ms: ms, route: route, error: reply[LampLink.errorKey] as? String)
    }

    private func fail(_ id: String, _ why: String) {
        guard current == id else { return }
        current = nil
        WKInterfaceDevice.current().play(.failure)
        result = "Lamp failed"
        resultAt = Date()
        resultOK = false
        let ms = Lamp.ms(since: started)
        DataProbe.shared.log("lamp", "failed after \(ms) ms: \(why)")
        report(ok: false, on: false, count: 0, total: Lamp.bulbs.count, ms: ms, route: direct == true ? "direct" : "iPhone", error: why)
    }

    /// the switch as the watch saw it, for the iPhone's lamp log (best effort; the watch's event log has it too)
    private func report(ok: Bool, on: Bool, count: Int, total: Int, ms: Int, route: String, error: String?) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
        var e: [String: Any] = [LampLink.okKey: ok, LampLink.onKey: on, LampLink.countKey: count, LampLink.totalKey: total,
                                LampLink.msKey: ms, LampLink.routeKey: route, LampLink.reasonKey: reason,
                                "t": Date().timeIntervalSince1970]
        if let error { e[LampLink.errorKey] = error }
        WCSession.default.sendMessage([LampLink.eventKey: e], replyHandler: nil, errorHandler: nil)
    }
}
