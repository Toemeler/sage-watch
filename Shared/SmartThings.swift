import Foundation

/// The SmartThings cloud: how the watch reaches the lamp without the iPhone. watchOS lets apps send web requests
/// but not the lamp's own UDP messages, so the way is watch -> SmartThings -> WiZ cloud -> bulb (about 0.7 s).
///
/// Signed in once on the PC (scripts/smartthings_setup.py), which puts smartthings.json into the iPhone app's
/// Documents. The iPhone passes it to the watch (application context); from then on the watch renews the access
/// itself (access 24 h, renewal 30 days, each renewal gives a new one), so only the watch ever renews.
struct STAuth: Codable, Equatable {
    var clientId: String
    var clientSecret: String
    var accessToken: String
    var refreshToken: String
    /// when the access token runs out (unix time)
    var expires: Double
    /// when the PC signed in: a newer sign-in replaces the watch's copy, the same one never does
    var issued: Double
    /// bulb IP -> SmartThings device id (only the bulbs the watch may switch)
    var devices: [String: String]
    /// bulb IP -> its SmartThings name
    var labels: [String: String]
    /// where to renew (nil: SmartThings' default)
    var tokenURL: String? = nil
}

enum SmartThings {
    /// UserDefaults and application-context key (JSON of STAuth)
    static let key = "smartThings"
    static let api = "https://api.smartthings.com/v1"
    static let tokenURL = URL(string: "https://auth-global.api.smartthings.com/oauth/token")!

    static var auth: STAuth? {
        get { decode(UserDefaults.standard.data(forKey: key)) }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    }

    static func decode(_ data: Data?) -> STAuth? {
        data.flatMap { try? JSONDecoder().decode(STAuth.self, from: $0) }
    }

    /// whether the SmartThings way can switch these bulbs
    static func covers(_ ips: [String]) -> Bool {
        guard let a = auth else { return false }
        return ips.contains { a.devices[$0] != nil }
    }

    /// a sign-in from the iPhone: taken when it is newer than the one here (keeps the watch's renewed tokens)
    @discardableResult
    static func adopt(_ data: Data?) -> Bool {
        guard let new = decode(data) else { return false }
        if let old = auth, old.issued >= new.issued {
            // same sign-in: only the bulb list may have changed
            if old.devices != new.devices || old.labels != new.labels {
                var a = old; a.devices = new.devices; a.labels = new.labels; auth = a
            }
            return false
        }
        auth = new
        return true
    }

    enum Failure: Error, CustomStringConvertible {
        case notSetUp, http(Int, String), noState
        var description: String {
            switch self {
            case .notSetUp: return "SmartThings not set up"
            case .http(let c, let s): return "SmartThings \(c) \(s)"
            case .noState: return "SmartThings: the lamp did not report its state"
            }
        }
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6
        c.timeoutIntervalForResource = 8
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    // MARK: access

    /// one renewal at a time (a renewal invalidates the previous renewal token)
    private actor Tokens {
        var running: Task<String, Error>?
        func token() async throws -> String {
            guard let a = SmartThings.auth else { throw Failure.notSetUp }
            // renew when less than half the access time is left (keeps the renewal chain alive with daily use)
            if a.expires - Date().timeIntervalSince1970 > 12 * 3600 { return a.accessToken }
            if let running { return try await running.value }
            let t = Task { try await SmartThings.renew(a) }
            running = t
            defer { running = nil }
            return try await t.value
        }
    }
    private static let tokens = Tokens()

    static func token() async throws -> String { try await tokens.token() }

    private static func renew(_ a: STAuth) async throws -> String {
        var req = URLRequest(url: a.tokenURL.flatMap(URL.init(string:)) ?? tokenURL)
        req.httpMethod = "POST"
        if !a.clientSecret.isEmpty {        // a public client (no secret) sends only its id
            let basic = Data("\(a.clientId):\(a.clientSecret)".utf8).base64EncodedString()
            req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form(["grant_type": "refresh_token", "client_id": a.clientId, "refresh_token": a.refreshToken])
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = j["access_token"] as? String else {
            throw Failure.http(code, String(data: data.prefix(120), encoding: .utf8) ?? "")
        }
        var n = SmartThings.auth ?? a
        n.accessToken = access
        if let r = j["refresh_token"] as? String { n.refreshToken = r }
        n.expires = Date().timeIntervalSince1970 + ((j["expires_in"] as? Double) ?? 86_400)
        SmartThings.auth = n
        return access
    }

    static func form(_ p: [String: String]) -> Data {
        var c = URLComponents()
        c.queryItems = p.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Data((c.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    }

    // MARK: the lamp

    private static func request(_ path: String, body: [String: Any]? = nil) async throws -> Any {
        var req = URLRequest(url: URL(string: api + path)!)
        req.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Failure.http(code, String(data: data.prefix(120), encoding: .utf8) ?? "") }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// on / off (nil: the lamp has no state, e.g. without power)
    static func isOn(_ device: String) async throws -> Bool? {
        let j = try await request("/devices/\(device)/components/main/capabilities/switch/status") as? [String: Any]
        guard let v = (j?["switch"] as? [String: Any])?["value"] as? String else { return nil }
        return v == "on"
    }

    static func set(_ device: String, on: Bool) async throws {
        _ = try await request("/devices/\(device)/commands",
                              body: ["commands": [["component": "main", "capability": "switch", "command": on ? "on" : "off"]]])
    }

    /// on at this brightness (1-100) and colour temperature (K)
    static func setLight(_ ips: [String], level: Int, kelvin: Int) async -> Bool {
        let ids = ips.compactMap { auth?.devices[$0] }
        guard !ids.isEmpty else { return false }
        var ok = false
        for id in ids {
            let body: [String: Any] = ["commands": [
                ["component": "main", "capability": "switch", "command": "on"],
                ["component": "main", "capability": "switchLevel", "command": "setLevel", "arguments": [max(1, min(100, level))]],
                ["component": "main", "capability": "colorTemperature", "command": "setColorTemperature", "arguments": [kelvin]],
            ]]
            if (try? await request("/devices/\(id)/commands", body: body)) != nil { ok = true }
        }
        return ok
    }

    /// the first of these bulbs' state (nil: none reported)
    static func firstState(_ ips: [String]) async -> Bool? {
        for id in ips.compactMap({ auth?.devices[$0] }) { if let s = try? await isOn(id) { return s } }
        return nil
    }

    /// Switches these bulbs: to `target` if given (setting the same state twice changes nothing), else on when the
    /// first one that reports is off, else off. Same answer as Lamp.toggle.
    static func toggle(_ ips: [String], target fixed: Bool? = nil) async -> [String: Any] {
        let started = Date()
        let ids = ips.compactMap { auth?.devices[$0] }
        func failed(_ why: String) -> [String: Any] {
            [LampLink.okKey: false, LampLink.errorKey: why, LampLink.totalKey: ips.count, LampLink.msKey: Lamp.ms(since: started)]
        }
        guard !ids.isEmpty else { return failed(Failure.notSetUp.description) }
        var state: Bool? = fixed.map { !$0 }
        var why = Failure.noState.description
        if state == nil {
            for id in ids {
                do { if let s = try await isOn(id) { state = s; break } } catch { why = "\(error)" }
            }
        }
        guard let on = state else { return failed(why) }
        let target = !on
        var count = 0
        var last: String?
        await withTaskGroup(of: String?.self) { g in
            for id in ids { g.addTask { do { try await set(id, on: target); return nil } catch { return "\(error)" } } }
            for await e in g { if let e { last = e } else { count += 1 } }
        }
        var reply: [String: Any] = [LampLink.okKey: count > 0, LampLink.onKey: target, LampLink.countKey: count,
                                    LampLink.totalKey: ids.count, LampLink.msKey: Lamp.ms(since: started)]
        if count == 0 { reply[LampLink.errorKey] = last ?? "SmartThings did not take it" }
        return reply
    }
}
