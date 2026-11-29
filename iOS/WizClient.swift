import Foundation
import Network

/// Talks to the WiZ bulbs over the local UDP API (port 38899, JSON, no auth). All bulbs are driven together.
enum WizClient {
    /// the bulbs (DHCP-reserved IPs)
    static let defaultBulbs = ["192.168.0.148", "192.168.0.71", "192.168.0.219"]
    static var bulbs: [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "wizBulbs") ?? []
        return saved.isEmpty ? defaultBulbs : saved
    }

    /// one request, one reply; nil when the bulb did not answer in `tries` short attempts (UDP is lossy)
    static func send(_ ip: String, method: String, params: [String: Any], timeout: Double = 0.4, tries: Int = 3) async -> [String: Any]? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["method": method, "params": params]) else { return nil }
        for _ in 0..<tries {
            if let r = await once(ip, body, timeout) { return r }
        }
        return nil
    }

    private static func once(_ ip: String, _ body: Data, _ timeout: Double) async -> [String: Any]? {
        await withCheckedContinuation { (cont: CheckedContinuation<[String: Any]?, Never>) in
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: 38899, using: .udp)
            let queue = DispatchQueue(label: "wiz.\(ip)")
            var done = false
            func finish(_ v: [String: Any]?) {
                guard !done else { return }
                done = true
                conn.cancel()
                cont.resume(returning: v)
            }
            conn.stateUpdateHandler = { s in if case .failed = s { queue.async { finish(nil) } } }
            conn.start(queue: queue)
            conn.send(content: body, completion: .contentProcessed { error in
                if error != nil { queue.async { finish(nil) }; return }
                conn.receiveMessage { data, _, _, _ in
                    let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    queue.async { finish(json?["result"] as? [String: Any] ?? json) }
                }
            })
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    /// getPilot of each bulb that answers
    static func pilots(_ ips: [String]? = nil) async -> [String: [String: Any]] {
        await withTaskGroup(of: (String, [String: Any]?).self) { g in
            for ip in ips ?? bulbs { g.addTask { (ip, await send(ip, method: "getPilot", params: [:])) } }
            var out: [String: [String: Any]] = [:]
            for await (ip, r) in g { if let r { out[ip] = r } }
            return out
        }
    }

    /// setPilot on these bulbs; the ones that acknowledged
    static func set(_ params: [String: Any], on ips: [String]) async -> Set<String> {
        await withTaskGroup(of: (String, Bool).self) { g in
            for ip in ips { g.addTask { (ip, await send(ip, method: "setPilot", params: params) != nil) } }
            var out = Set<String>()
            for await (ip, ok) in g where ok { out.insert(ip) }
            return out
        }
    }

    /// (bulbs answering, any of them on)
    static func status() async -> (count: Int, on: Bool) {
        let p = await pilots()
        return (p.count, p.values.contains { $0["state"] as? Bool == true })
    }
}

/// Switches the lamps for the watch: one switch per request id (the watch repeats a request until it gets the
/// answer), one switch at a time, and every bulb checked afterwards and set again until it reports the new state.
actor LampSwitcher {
    static let shared = LampSwitcher()

    private var done: [String: [String: Any]] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<[String: Any], Never>] = [:]
    private var tail: Task<[String: Any], Never>?

    func toggle(id: String) async -> [String: Any] {
        if let r = done[id] { return r }
        if let t = inFlight[id] { return await t.value }
        let previous = tail
        let t = Task { () -> [String: Any] in
            _ = await previous?.value
            return await Self.run()
        }
        inFlight[id] = t
        tail = t
        let r = await t.value
        inFlight[id] = nil
        done[id] = r
        order.append(id)
        if order.count > 50 { done[order.removeFirst()] = nil }
        return r
    }

    private static func run() async -> [String: Any] {
        let started = Date()
        let all = WizClient.bulbs
        let before = await WizClient.pilots(all)
        guard !before.isEmpty else {
            return [LampLink.okKey: false, LampLink.errorKey: "no bulb answered (home Wi-Fi? Local Network allowed?)",
                    LampLink.totalKey: all.count, LampLink.msKey: ms(since: started)]
        }
        // any bulb on: all off; all off: all on
        let target = !before.values.contains { $0["state"] as? Bool == true }
        let params: [String: Any] = ["state": target]
        var pending = Array(before.keys)
        var confirmed = Set<String>()
        for _ in 0..<4 where !pending.isEmpty {
            _ = await WizClient.set(params, on: pending)
            let after = await WizClient.pilots(pending)
            for (ip, p) in after where p["state"] as? Bool == target { confirmed.insert(ip) }
            pending = pending.filter { !confirmed.contains($0) }
        }
        var reply: [String: Any] = [LampLink.okKey: !confirmed.isEmpty, LampLink.onKey: target,
                                    LampLink.countKey: confirmed.count, LampLink.totalKey: all.count,
                                    LampLink.msKey: ms(since: started)]
        if confirmed.isEmpty { reply[LampLink.errorKey] = "the bulbs did not take the change" }
        else if !pending.isEmpty { reply[LampLink.errorKey] = "\(pending.count) bulb(s) did not confirm" }
        return reply
    }

    private static func ms(since d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }
}
