import Foundation

/// Where the user's own switch on the internet is, and the key to it. Never in the project, in a build or in a log.
struct SwitchKey: Codable, Equatable {
    var host: String
    var key: String
}

extension SwitchKey {
    static let scheme = "sageflow"

    /// the code the user scans: sageflow://switch?host=...&key=...
    init?(_ link: URL) {
        guard link.scheme?.lowercased() == Self.scheme, link.host == "switch",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems, items.count == 2,
              let host = items.first(where: { $0.name == "host" })?.value?.lowercased(), let key = items.first(where: { $0.name == "key" })?.value,
              // a plain name: no port, no path, nobody in front of it
              host.range(of: "^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", options: .regularExpression) != nil, host.count < 254,
              key.range(of: "^[A-Za-z0-9._~+/=-]{16,256}$", options: .regularExpression) != nil else { return nil }
        self.init(host: host, key: key)
    }
}

/// To the lamp over the internet, without the iPhone: the switch takes a fixed state and passes it on to Google Home.
/// What it accepts has not reached the lamp yet. That happens about a second later, and what the lamp then says itself is
/// there after about five.
struct FlowSwitchWay: LampWay {
    /// one web request to the switch: no body only reads
    typealias Line = (_ key: SwitchKey, _ path: String, _ body: Data?, _ until: Date) async throws -> (status: Int, data: Data)

    /// Google Home has one rule for each value, so there are only steps, percent
    static let step = Int((LightDesign.levelStep * 100).rounded())

    let line: Line
    /// nil: not set up
    let key: () -> SwitchKey?
    /// the colours the switch knows, number one first
    var palette = LampPreset.all.map(\.tint)
    var now: () -> Date = { Date() }
    var pause: (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }

    /// every command costs a request and sets off a rule
    var rest: Double { LightDesign.crownRest }
    var perMinute: Int { LightDesign.perMinute }

    private var skills: LampSkills { LampSkills(level: true, white: LampCommand.kelvins, colour: true, only: palette) }

    /// What the lamp was told last or what it has said itself, whichever is newer.
    func read(until: Date) async throws -> LampReport {
        let s = try await look(until)
        guard max(s.light?.at ?? 0, s.seen?.at ?? 0) > 0 else { return LampReport(skills: skills) }
        return report(s, lamp: s.said)
    }

    /// The colour goes first. Also what the lamp seems to do already is sent: every press counts.
    func send(_ command: LampCommand, until: Date) async throws -> LampReport {
        let c = stepped(command)
        if let tint = c.tint {
            guard let n = palette.firstIndex(of: tint) else { throw LampFault.noAnswer }
            _ = try await ask("do", ["id": "color", "level": n + 1], until)
        }
        var light: [String: Any] = ["id": "light"]
        if let level = c.level { light["level"] = level } else { light["on"] = c.on }
        // switched on without a brightness, it says which one the lamp had before
        let told = try JSONDecoder().decode(Told.self, from: try await ask("do", light, until)).light
        return LampReport(state: LampState(on: c.on, level: c.level ?? told?.level, tint: c.tint), proven: false)
    }

    /// A lamp that already was like that has nothing to say, so silence is no error.
    func check() async -> LampReport? {
        guard (try? await pause(LightDesign.lampSays + 0.5)) != nil,
              let s = try? await look(now().addingTimeInterval(LightDesign.lampFails)), s.said else { return nil }
        return report(s, lamp: true)
    }

    // MARK: inside

    private func stepped(_ c: LampCommand) -> LampCommand {
        LampCommand(on: c.on, level: c.level.map { Int((Double($0) / Double(Self.step)).rounded()) * Self.step }, tint: c.tint)
    }

    private func report(_ s: Told, lamp: Bool) -> LampReport {
        let one = lamp ? s.seen : s.light, n = s.color?.last ?? 0
        // off says nothing about the brightness it had before
        return LampReport(state: LampState(on: one?.on, level: one?.level ?? s.light?.level, tint: palette.indices.contains(n - 1) ? palette[n - 1] : nil),
                          skills: skills, proven: lamp)
    }

    private func look(_ until: Date) async throws -> Told { try JSONDecoder().decode(Told.self, from: try await ask("state", nil, until)) }

    private func ask(_ path: String, _ command: [String: Any]?, _ until: Date) async throws -> Data {
        guard let key = key() else { throw LampFault.noSwitch }
        /// `at`: milliseconds since 1970, too large for the whole numbers of some watches
        func go(_ at: Int64) async throws -> (status: Int, data: Data) {
            var body: Data?
            if var c = command {
                c["at"] = at
                body = try JSONSerialization.data(withJSONObject: c, options: .sortedKeys)
            }
            return try await line(key, path, body, until)
        }
        let start = now()
        var answer = try await go(Int64((start.timeIntervalSince1970 * 1000).rounded()))
        // The clock of this watch is wrong: once more with the time of the switch. But not if the command really was so slow.
        if answer.status == 409, now().timeIntervalSince(start) < 3,
           let r = try? JSONDecoder().decode(Refused.self, from: answer.data), r.error == "late", let time = r.now {
            answer = try await go(Int64(time.rounded()))
        }
        switch answer.status {
        case 200: return answer.data
        case 401: throw LampFault.wrongKey
        case 409: throw LampFault.late
        case 429: throw LampFault.tooMany
        default: throw LampFault.noAnswer
        }
    }

    private struct Told: Decodable {
        struct One: Decodable {
            var on: Bool
            var brightness: Int
            /// milliseconds since 1970, the switch's own time; 0: never
            var at: Double?
            /// the last number of a button
            var last: Int?
            var level: Int? { brightness > 0 ? brightness : nil }
        }

        /// what was asked last
        var light: One?
        /// what the real lamp does
        var seen: One?
        var color: One?
        /// the lamp has said something since
        var said: Bool { (seen?.at ?? 0) > (light?.at ?? 0) }
    }

    private struct Refused: Decodable {
        var error: String?
        var now: Double?
    }
}

/// The first way, and the second when the first does not get through. Both only carry fixed states, so it does no harm
/// if a command arrives on both.
struct LampRoute: LampWay {
    let first: LampWay, second: LampWay

    var rest: Double { first.rest }
    var perMinute: Int { first.perMinute }

    func read(until: Date) async throws -> LampReport { try await go(until) { try await $0.read(until: until) } }
    func send(_ command: LampCommand, until: Date) async throws -> LampReport { try await go(until) { try await $0.send(command, until: until) } }
    /// the second way always knows at once
    func check() async -> LampReport? { await first.check() }

    private func go(_ until: Date, _ what: (LampWay) async throws -> LampReport) async throws -> LampReport {
        do { return try await what(first) } catch {
            let why = LampFault(error)
            // a newer command was faster: not once more on the other way. And in less than a second the iPhone cannot do it.
            if why == .late || until.timeIntervalSinceNow < 1 { throw why }
            do {
                var r = try await what(second)
                // what can be chosen is decided by the first way, as soon as there is one
                if why != .noSwitch { r.skills = nil }
                return r
            } catch {
                guard why == .noSwitch else { throw why }
                // the iPhone may have handed over the key just now
                do { return try await what(first) } catch let again { throw LampFault(again) == .noSwitch ? LampFault(error) : LampFault(again) }
            }
        }
    }
}
