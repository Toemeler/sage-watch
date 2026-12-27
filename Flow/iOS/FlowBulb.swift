import Foundation

/// what a WiZ lamp answers; every field can be missing
struct BulbAnswer: Decodable {
    struct Result: Decodable {
        var mac: String?
        var state: Bool?
        var dimming: Int?
        var temp: Int?
        var r: Int?
        var g: Int?
        var b: Int?
        var success: Bool?
        var moduleName: String?
    }

    var method: String?
    var result: Result?
}

/// Which lamp the user has called theirs. Another one at the same address, in another home, is never switched.
struct BulbOwner: Codable, Equatable {
    var mac: String
    var module: String

    var skills: LampSkills {
        let name = module.uppercased()
        if name.contains("RGB") { return LampSkills(level: true, white: LampCommand.kelvins, colour: true) }
        if name.contains("TW") { return LampSkills(level: true, white: 2700...6500) }
        return LampSkills(level: name.contains("DW"))
    }
}

/// The user's lamp in the home network, over its own local language (WiZ, UDP 38899).
struct FlowBulb {
    /// one question, one answer, given up at the time
    typealias Line = (_ question: Data, _ method: String, _ until: Date) async throws -> BulbAnswer.Result

    let line: Line
    var memory = LampMemory()

    var owner: BulbOwner? {
        get { memory.read("lamp.owner") }
        nonmutating set { memory.write(newValue, "lamp.owner") }
    }

    /// which lamp is there; changes nothing
    func introduce(until: Date) async throws -> BulbOwner {
        let a = try await line(Self.question("getSystemConfig"), "getSystemConfig", until)
        guard let mac = a.mac else { throw LampFault.noAnswer }
        return BulbOwner(mac: mac, module: a.moduleName ?? "")
    }

    func read(until: Date) async throws -> LampReport {
        LampReport(state: try await look(until), skills: owner?.skills)
    }

    func send(_ command: LampCommand, until: Date) async throws -> LampReport {
        // first make sure whose lamp it is, every time
        let now = try await look(until)
        guard try await line(Self.question(command), "setPilot", until).success == true else { throw LampFault.noAnswer }
        return LampReport(state: command.applied(to: now))
    }

    /// what the watch gets
    func answer(_ message: [String: Any]) async -> [String: Any] {
        do {
            guard let end = message[LampLink.until] as? Double else { throw LampFault.noAnswer }
            let until = Date(timeIntervalSince1970: end)
            switch message[LampLink.ask] as? String {
            case LampLink.read?:
                var report = try await read(until: until)
                report.presets = memory.presets
                return LampLink.pack(report)
            case LampLink.set?:
                guard let command = LampLink.command(message) else { throw LampFault.noAnswer }
                return LampLink.pack(try await send(command, until: until))
            default: throw LampFault.noAnswer
            }
        } catch { return LampLink.pack(LampFault(error)) }
    }

    private func look(_ until: Date) async throws -> LampState {
        guard let owner else { throw LampFault.notMine }
        let a = try await line(Self.question("getPilot"), "getPilot", until)
        guard let on = a.state else { throw LampFault.noAnswer }
        guard a.mac == owner.mac else { throw LampFault.notMine }
        var s = LampState(on: on, level: a.dimming)
        if let k = a.temp, k > 0 {
            s.tint = .white(k)
        } else if let r = a.r, let g = a.g, let b = a.b {
            s.tint = LampTint(red: r, green: g, blue: b)
        }
        return s
    }

    static func question(_ command: LampCommand) -> Data {
        var p: [String: Any] = ["state": command.on]
        if let level = command.level { p["dimming"] = level }
        if case let .white(k)? = command.tint { p["temp"] = k }
        if let c = command.tint?.rgb {
            p["r"] = c.red
            p["g"] = c.green
            p["b"] = c.blue
        }
        return question("setPilot", p)
    }

    private static func question(_ method: String, _ params: [String: Any] = [:]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["method": method, "params": params], options: .sortedKeys)) ?? Data()
    }
}
