import Foundation

/// Switches the lamps for the watch: one switch per request id (the watch repeats a request until it gets the
/// answer), one switch at a time.
actor LampSwitcher {
    static let shared = LampSwitcher()

    private var done: [String: [String: Any]] = [:]
    private var order: [String] = []
    private var inFlight: [String: Task<[String: Any], Never>] = [:]
    private var tail: Task<[String: Any], Never>?

    func toggle(id: String, ips: [String] = Lamp.bulbs) async -> [String: Any] {
        if let r = done[id] { return r }
        if let t = inFlight[id] { return await t.value }
        let previous = tail
        let t = Task { () -> [String: Any] in
            _ = await previous?.value
            return await Lamp.toggle(ips)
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
}
