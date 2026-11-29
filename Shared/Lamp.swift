import Foundation
import Network

/// Watch → iPhone: switch the WiZ lamps. The watch tries the bulbs directly first (watchOS may not allow it);
/// otherwise it asks the iPhone, which talks to the bulbs on the home network (local WiZ API, UDP 38899).
///
/// [commandKey: toggle, idKey: <uuid>, reasonKey: <gesture>] with reply [okKey, onKey, countKey, totalKey, errorKey].
/// The watch sends the same id again until it gets a reply; the iPhone switches once per id.
enum LampLink {
    static let commandKey = "lamp"
    static let toggle = "toggle"
    static let idKey = "lampID"
    static let reasonKey = "lampReason"
    static let targetKey = "lampTarget"  // Lamp.all or one bulb's IP
    /// [commandKey: light, targetKey, levelKey: 10-100, kelvinKey: 2200-6500]: on at this brightness and colour
    static let light = "light"
    static let levelKey = "level"
    static let kelvinKey = "kelvin"

    static let okKey = "ok"
    static let onKey = "on"
    static let countKey = "count"        // bulbs that took the change when the answer was sent
    static let totalKey = "total"        // bulbs known
    static let errorKey = "error"
    static let msKey = "ms"              // how long the switch took

    /// iPhone → watch (application context): which gesture switches which lamp, [gesture rawValue: target]
    static let targetsKey = "lampTargets"
    /// iPhone → watch (application context): the bulbs' names, [IP: name]
    static let namesKey = "bulbNames"
    /// watch → iPhone: one lamp switch as the watch saw it, for the lab's log
    static let eventKey = "lampEvent"
    static let routeKey = "route"        // "direct" or "iPhone"
}

/// The WiZ bulbs over the local UDP API (port 38899, JSON, no auth). All bulbs are driven together.
enum Lamp {
    /// the bulbs (DHCP-reserved IPs)
    static let bulbs = ["192.168.0.148", "192.168.0.71", "192.168.0.219"]

    /// the only bulbs the watch switches (Tom's own lamp); the others are left alone
    static let mine = ["192.168.0.71"]

    /// a target meaning all of the watch's bulbs
    static let all = "all"

    /// the bulbs a target means: one of the watch's bulbs, else all of them (never the others' lamps)
    static func ips(_ target: String) -> [String] {
        mine.contains(target) ? [target] : mine
    }

    /// the bulbs' names, set on the iPhone (the watch gets a copy)
    static var names: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: LampLink.namesKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: LampLink.namesKey) }
    }

    static func name(_ ip: String) -> String {
        if let n = names[ip], !n.isEmpty { return n }
        if let n = SmartThings.auth?.labels[ip], !n.isEmpty { return n }
        return "Lamp \((bulbs.firstIndex(of: ip) ?? 0) + 1)"
    }

    static func targetName(_ target: String) -> String {
        mine.count == 1 ? name(mine[0]) : (mine.contains(target) ? name(target) : "My lamps")
    }

    /// one attempt's outcome: the bulb's result, or why there is none
    struct Outcome {
        var json: [String: Any]?
        var why: String?
    }

    /// one request, one reply; retried `tries` times (UDP is lossy). Gives up at once when the network refuses.
    static func send(_ ip: String, method: String, params: [String: Any] = [:], timeout: Double = 0.25, tries: Int = 4) async -> Outcome {
        guard let body = try? JSONSerialization.data(withJSONObject: ["method": method, "params": params]) else { return Outcome(why: "bad request") }
        var last = Outcome(why: "no answer")
        for _ in 0..<tries {
            last = await once(ip, body, timeout)
            if last.json != nil { return last }
            if last.refused { return last }
        }
        return last
    }

    private static func once(_ ip: String, _ body: Data, _ timeout: Double) async -> Outcome {
        await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: 38899, using: .udp)
            let queue = DispatchQueue(label: "wiz.\(ip)")
            var done = false
            func finish(_ o: Outcome) {
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: o)
            }
            conn.stateUpdateHandler = { s in
                switch s {
                case .failed(let e): queue.async { finish(Outcome(why: "refused: \(e.localizedDescription)")) }
                case .waiting(let e): queue.async { finish(Outcome(why: "refused: \(e.localizedDescription)")) }   // no route, or Local Network not allowed
                default: break
                }
            }
            conn.start(queue: queue)
            conn.send(content: body, completion: .contentProcessed { error in
                if let error { queue.async { finish(Outcome(why: "refused: \(error.localizedDescription)")) }; return }
                conn.receiveMessage { data, _, _, _ in
                    let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    queue.async { finish(json.map { Outcome(json: $0["result"] as? [String: Any] ?? $0) } ?? Outcome(why: "bad answer")) }
                }
            })
            queue.asyncAfter(deadline: .now() + timeout) { finish(Outcome(why: "no answer")) }
        }
    }

    /// the first bulb's on/off state (does not wait for the others); nil and why when none answered
    static func firstState(_ ips: [String] = bulbs, timeout: Double = 0.25, tries: Int = 4) async -> (on: Bool?, why: String?) {
        let first = First<(on: Bool?, why: String?)>(count: ips.count, fallback: (nil, "no bulb answered"))
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            first.whenDone = { cont.resume() }
            for ip in ips {
                Task {
                    let o = await send(ip, method: "getPilot", timeout: timeout, tries: tries)
                    if let state = o.json?["state"] as? Bool { first.win((state, nil)) } else { first.lose(o.why) }
                }
            }
        }
        return first.value
    }

    /// getPilot of each bulb that answers (state, dimming, ...)
    static func pilots(_ ips: [String] = bulbs) async -> [String: [String: Any]] {
        await withTaskGroup(of: (String, [String: Any]?).self) { g in
            for ip in ips { g.addTask { (ip, await send(ip, method: "getPilot").json) } }
            var out: [String: [String: Any]] = [:]
            for await (ip, r) in g { if let r { out[ip] = r } }
            return out
        }
    }

    /// setPilot on these bulbs at once; the ones that took it
    static func set(_ ips: [String], _ params: [String: Any]) async -> Set<String> {
        await withTaskGroup(of: (String, Bool).self) { g in
            for ip in ips { g.addTask { (ip, await send(ip, method: "setPilot", params: params, tries: 6).json != nil) } }
            var out = Set<String>()
            for await (ip, ok) in g where ok { out.insert(ip) }
            return out
        }
    }

    /// (bulbs answering, any of them on); waits for all of them
    static func status(_ ips: [String] = bulbs) async -> (count: Int, on: Bool, why: String?) {
        await withTaskGroup(of: Outcome.self) { g in
            for ip in ips { g.addTask { await send(ip, method: "getPilot") } }
            var count = 0, on = false
            var why: String?
            for await o in g {
                if let j = o.json { count += 1; if j["state"] as? Bool == true { on = true } } else { why = o.why }
            }
            return (count, on, why)
        }
    }

    /// Switches all bulbs: on when the first bulb that answers is off, else off. Answers as soon as the first bulb
    /// took the change (the others keep being sent the change in the background).
    static func toggle(_ ips: [String] = bulbs, timeout: Double = 0.25, tries: Int = 4) async -> [String: Any] {
        let started = Date()
        let state = await firstState(ips, timeout: timeout, tries: tries)
        guard let on = state.on else {
            return [LampLink.okKey: false, LampLink.errorKey: state.why ?? "no bulb answered",
                    LampLink.totalKey: ips.count, LampLink.msKey: ms(since: started)]
        }
        let target = !on
        let first = First<Bool>(count: ips.count, fallback: false)
        let acked = Counter()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            first.whenDone = { cont.resume() }
            for ip in ips {
                Task {
                    let o = await send(ip, method: "setPilot", params: ["state": target], timeout: timeout, tries: tries + 2)
                    if o.json != nil { acked.add(); first.win(true) } else { first.lose(o.why) }
                }
            }
        }
        // the first bulb took it: give the others a moment so the count is right, but do not wait for a lost one
        let until = Date().addingTimeInterval(0.15)
        while first.value, acked.value < ips.count, Date() < until { try? await Task.sleep(nanoseconds: 20_000_000) }
        var reply: [String: Any] = [LampLink.okKey: first.value, LampLink.onKey: target, LampLink.countKey: acked.value,
                                    LampLink.totalKey: ips.count, LampLink.msKey: ms(since: started)]
        if !first.value { reply[LampLink.errorKey] = first.why ?? "the bulbs did not take the change" }
        return reply
    }

    static func ms(since d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }
}

/// The first of several parallel attempts to succeed, or the fallback when all failed. Thread-safe.
final class First<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private var finished = false
    private(set) var value: T
    private(set) var why: String?
    var whenDone: (() -> Void)? {
        didSet { lock.lock(); let fire = finished || left == 0; lock.unlock(); if fire { done() } }
    }
    private var fired = false

    init(count: Int, fallback: T) {
        left = count
        value = fallback
    }

    func win(_ v: T) {
        lock.lock()
        if !finished { finished = true; value = v }
        left -= 1
        lock.unlock()
        done()
    }

    func lose(_ reason: String?) {
        lock.lock()
        left -= 1
        if why == nil { why = reason }
        let all = left <= 0
        lock.unlock()
        if all { done() }
    }

    private func done() {
        lock.lock()
        guard !fired, finished || left <= 0, let f = whenDone else { lock.unlock(); return }
        fired = true
        lock.unlock()
        f()
    }
}

/// a thread-safe counter
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }
}

private extension Lamp.Outcome {
    var refused: Bool { why?.hasPrefix("refused") == true }
}
