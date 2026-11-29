import Foundation
import WatchConnectivity
import WatchKit

/// Switches Tom's lamp (only the watch's own bulbs, Lamp.mine) from a gesture, a button or the watch-face
/// complication. Silent: the screen shows "Tom on / off / failed".
///
/// The ways, in order:
/// 1. directly over the home network (only if watchOS lets the app send UDP, tried once at start)
/// 2. through the iPhone when it is reachable (fastest, ~0.3-0.8 s); resent every second
/// 3. through SmartThings (web requests, ~0.7 s): when the iPhone is not reachable, or has not answered in 2.5 s
final class LampSwitch: ObservableObject {
    static let shared = LampSwitch()

    /// the newest result, for the watch screen
    @Published private(set) var result: String?
    @Published private(set) var resultAt: Date?
    @Published private(set) var resultOK = true
    /// which gesture switches which lamp (Lamp.all or a bulb's IP), set on the iPhone
    @Published private(set) var targets: [GestureKind: String]
    /// the bulbs' names (from the iPhone)
    @Published private(set) var names: [String: String] = Lamp.names
    /// whether SmartThings is set up (the iPhone passes the sign-in on)
    @Published private(set) var cloud = SmartThings.auth != nil
    var kinds: Set<GestureKind> { Set(targets.keys) }
    /// whether the watch reaches the bulbs itself (nil: not tried yet)
    @Published private(set) var direct: Bool?

    static let patience: TimeInterval = 8
    static let resendEvery: TimeInterval = 1
    /// no answer from the iPhone this long: SmartThings takes over
    static let phoneGrace: TimeInterval = 2.5

    private var current: String?          // the request still waiting for its answer (main thread)
    private var started = Date()
    private var deadline = Date()
    private var reason = ""
    private var probing = false
    private var target_ = Lamp.all
    private var cloudTried = false
    /// the lamp's state when the request began (read from SmartThings alongside), so a late SmartThings
    /// fallback sets a fixed state and cannot undo a switch the iPhone made meanwhile
    private var startState: Bool?
    private var lastAsk = Date.distantPast

    private init() {
        targets = Self.decode(UserDefaults.standard.dictionary(forKey: LampLink.targetsKey) as? [String: String] ?? [:])
    }

    private static func decode(_ raw: [String: String]) -> [GestureKind: String] {
        var out: [GestureKind: String] = [:]
        for (k, v) in raw { if let kind = GestureKind(rawValue: k) { out[kind] = v } }
        return out
    }

    /// from the iPhone's application context (main thread)
    func setTargets(_ raw: [String: String]) {
        UserDefaults.standard.set(raw, forKey: LampLink.targetsKey)
        let next = Self.decode(raw)
        guard next != targets else { return }
        targets = next
        DataProbe.shared.lampKindsChanged(kinds)
        DataProbe.shared.log("lamp", "gestures: \(raw.isEmpty ? "none" : raw.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))")
        probeDirect()
    }

    /// from the iPhone's application context (main thread)
    func setNames(_ raw: [String: String]) {
        Lamp.names = raw
        names = raw
    }

    /// the SmartThings sign-in from the iPhone's application context (main thread)
    func setCloud(_ data: Data) {
        if SmartThings.adopt(data) {
            DataProbe.shared.log("lamp", "SmartThings: signed in, \(SmartThings.auth?.devices.count ?? 0) lamp(s)")
            lastFresh = .distantPast
            keepFresh()
        }
        cloud = SmartThings.auth != nil
        names = Lamp.names
    }

    /// renews the SmartThings access when it runs out soon (each renewal also extends the renewal itself), so the
    /// login stays alive even when the lamp is not used for weeks; at most once an hour
    private var lastFresh = Date.distantPast
    func keepFresh() {
        guard SmartThings.auth != nil, Date().timeIntervalSince(lastFresh) > 3600 else { return }
        lastFresh = Date()
        Task {
            do { _ = try await SmartThings.token() }
            catch { await MainActor.run { DataProbe.shared.log("lamp", "SmartThings renewal: \(error)") } }
        }
    }

    /// tries the bulbs from the watch once, quietly (main thread)
    func probeDirect() {
        guard direct == nil, !probing else { return }
        probing = true
        Task {
            let s = await Lamp.status(Lamp.mine)
            await MainActor.run {
                self.probing = false
                self.direct = s.count > 0
                DataProbe.shared.log("lamp", s.count > 0 ? "direct: \(s.count) bulb(s) answer the watch" : "direct: blocked (\(s.why ?? "no answer")), via iPhone / SmartThings")
            }
        }
    }

    /// a lamp gesture (main thread)
    func toggle(from kind: GestureKind) {
        toggle(target: targets[kind] ?? Lamp.all, reason: kind.rawValue)
    }

    /// switches this target (Lamp.all or a bulb's IP): on when it is off, else off (main thread)
    func toggle(target: String, reason why: String) {
        // one tap can arrive twice (complication URL and scene activation): ignore a repeat within a second
        guard Date().timeIntervalSince(lastAsk) > 1 || current == nil else { return }
        lastAsk = Date()
        let id = UUID().uuidString
        current = id
        started = Date()
        deadline = started.addingTimeInterval(Self.patience)
        reason = why
        target_ = target
        cloudTried = false
        startState = nil
        if SmartThings.covers(Lamp.ips(target)), direct != true {
            let ips = Lamp.ips(target)
            Task { let s = await SmartThings.firstState(ips); await MainActor.run { if self.current == id { self.startState = s } } }
        }
        result = "\(who)…"
        resultAt = Date()
        resultOK = true
        if direct == true {
            Task {
                let reply = await Lamp.toggle(Lamp.ips(target))
                await MainActor.run {
                    guard self.current == id else { return }
                    if reply[LampLink.okKey] as? Bool == true {
                        self.finish(id, reply, route: "direct")
                    } else {
                        // the bulb did not answer the watch this time: the other ways, and keep using them
                        self.direct = false
                        DataProbe.shared.log("lamp", "direct failed (\(reply[LampLink.errorKey] as? String ?? "?"))")
                        self.otherWay(id)
                    }
                }
            }
        } else {
            otherWay(id)
        }
        if direct == nil { probeDirect() }
        keepFresh()
    }

    private var who: String { target_ == Lamp.all && Lamp.mine.count > 1 ? "Lamps" : Lamp.name(Lamp.ips(target_)[0]) }

    private var phoneReachable: Bool {
        WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable
    }

    /// the iPhone if it is there, else SmartThings
    private func otherWay(_ id: String) {
        if !phoneReachable, SmartThings.covers(Lamp.ips(target_)) { viaCloud(id) } else { viaPhone(id) }
    }

    // MARK: brightness and colour (the wake-up sunrise)

    /// Tom's lamp on at this brightness and colour, quietly (no screen news). Through the iPhone when it is
    /// reachable, SmartThings when not or when the iPhone has not answered in 2.5 s. Setting the same light twice
    /// changes nothing, so both ways may run. (main thread)
    func setLight(level: Int, kelvin: Int, note: String) {
        let ips = Lamp.mine
        var answered = false
        let started = Date()
        let viaCloud = {
            guard SmartThings.covers(ips) else { return }
            Task {
                let ok = await SmartThings.setLight(ips, level: level, kelvin: kelvin)
                await MainActor.run {
                    DataProbe.shared.log("lamp", "\(note): \(level) % \(kelvin) K SmartThings \(ok ? "ok" : "failed"), \(Lamp.ms(since: started)) ms")
                }
            }
        }
        guard phoneReachable else { return viaCloud() }
        let message: [String: Any] = [LampLink.commandKey: LampLink.light, LampLink.targetKey: Lamp.all,
                                      LampLink.levelKey: level, LampLink.kelvinKey: kelvin]
        WCSession.default.sendMessage(message, replyHandler: { reply in
            DispatchQueue.main.async {
                answered = true
                let ok = reply[LampLink.okKey] as? Bool == true
                DataProbe.shared.log("lamp", "\(note): \(level) % \(kelvin) K iPhone \(ok ? "ok" : "failed"), \(Lamp.ms(since: started)) ms")
                if !ok { viaCloud() }
            }
        }, errorHandler: { _ in DispatchQueue.main.async { if !answered { answered = true; viaCloud() } } })
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.phoneGrace) { if !answered { answered = true; viaCloud() } }
    }

    // MARK: through the iPhone

    private func viaPhone(_ id: String) {
        send(id)
        watchdog(id)
    }

    /// (re)sends the request; the iPhone answers each id once and repeats that answer for a repeated id
    private func send(_ id: String) {
        guard current == id, phoneReachable else { return }      // the watchdog sends again
        let message: [String: Any] = [LampLink.commandKey: LampLink.toggle, LampLink.idKey: id, LampLink.reasonKey: reason,
                                      LampLink.targetKey: target_]
        WCSession.default.sendMessage(message, replyHandler: { reply in
            DispatchQueue.main.async { self.answered(id, reply) }
        }, errorHandler: { _ in })                                    // the watchdog sends again
    }

    /// every second while unanswered: send again; after a moment without answer: SmartThings; at the deadline: fail
    private func watchdog(_ id: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resendEvery) {
            guard self.current == id else { return }
            if !self.cloudTried, SmartThings.covers(Lamp.ips(self.target_)),
               Date().timeIntervalSince(self.started) >= Self.phoneGrace || !self.phoneReachable {
                // no answer yet: SmartThings instead (the iPhone's request is dropped, so it cannot switch twice later)
                let next = UUID().uuidString
                self.current = next
                DataProbe.shared.log("lamp", "iPhone silent, SmartThings")
                return self.viaCloud(next)
            }
            if Date() >= self.deadline { return self.fail(id, "no answer from the iPhone") }
            self.send(id)
            self.watchdog(id)
        }
    }

    private func answered(_ id: String, _ reply: [String: Any]) {
        guard current == id else { return }             // a late second answer to the same request
        guard reply[LampLink.okKey] as? Bool == true else {
            let why = reply[LampLink.errorKey] as? String ?? "no answer from the lamps"
            if !cloudTried, SmartThings.covers(Lamp.ips(target_)) {
                let next = UUID().uuidString
                current = next
                DataProbe.shared.log("lamp", "iPhone: \(why), SmartThings")
                return viaCloud(next)
            }
            if Date().addingTimeInterval(1.5) < deadline {
                // a new id: the iPhone must really try again, not repeat its answer
                let next = UUID().uuidString
                current = next
                result = "\(who): retrying"
                resultAt = Date()
                DataProbe.shared.log("lamp", "iPhone: \(why), again")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.viaPhone(next) }
                return
            }
            return fail(id, why)
        }
        finish(id, reply, route: "iPhone")
    }

    // MARK: through SmartThings

    private func viaCloud(_ id: String) {
        cloudTried = true
        let ips = Lamp.ips(target_)
        let fixed = startState.map { !$0 }
        Task {
            let reply = await SmartThings.toggle(ips, target: fixed)
            await MainActor.run {
                guard self.current == id else { return }
                if reply[LampLink.okKey] as? Bool == true { self.finish(id, reply, route: "SmartThings") }
                else if self.phoneReachable, Date() < self.deadline {
                    DataProbe.shared.log("lamp", "SmartThings: \(reply[LampLink.errorKey] as? String ?? "?"), iPhone")
                    self.viaPhone(id)
                } else { self.fail(id, reply[LampLink.errorKey] as? String ?? "SmartThings failed") }
            }
        }
    }

    // MARK: result

    private func finish(_ id: String, _ reply: [String: Any], route: String) {
        current = nil
        let on = reply[LampLink.onKey] as? Bool ?? false
        let count = reply[LampLink.countKey] as? Int ?? 0
        let total = reply[LampLink.totalKey] as? Int ?? 0
        let ms = Lamp.ms(since: started)
        result = "\(who) \(on ? "on" : "off")"
        if count < total { result! += " (\(count)/\(total))" }
        resultAt = Date()
        resultOK = true
        DataProbe.shared.log("lamp", "\(on ? "on" : "off") \(count)/\(total) \(route), \(ms) ms (bulbs \(reply[LampLink.msKey] as? Int ?? 0) ms)")
        report(ok: true, on: on, count: count, total: total, ms: ms, route: route, error: reply[LampLink.errorKey] as? String)
    }

    private func fail(_ id: String, _ why: String) {
        guard current == id else { return }
        current = nil
        result = "\(who) failed"
        resultAt = Date()
        resultOK = false
        let ms = Lamp.ms(since: started)
        DataProbe.shared.log("lamp", "failed after \(ms) ms: \(why)")
        report(ok: false, on: false, count: 0, total: Lamp.ips(target_).count, ms: ms,
               route: cloudTried ? "SmartThings" : (direct == true ? "direct" : "iPhone"), error: why)
    }

    /// the switch as the watch saw it, for the iPhone's lamp log (best effort; the watch's event log has it too)
    private func report(ok: Bool, on: Bool, count: Int, total: Int, ms: Int, route: String, error: String?) {
        guard phoneReachable else { return }
        var e: [String: Any] = [LampLink.okKey: ok, LampLink.onKey: on, LampLink.countKey: count, LampLink.totalKey: total,
                                LampLink.msKey: ms, LampLink.routeKey: route, LampLink.reasonKey: reason, LampLink.targetKey: target_,
                                "t": Date().timeIntervalSince1970]
        if let error { e[LampLink.errorKey] = error }
        WCSession.default.sendMessage([LampLink.eventKey: e], replyHandler: nil, errorHandler: nil)
    }
}
