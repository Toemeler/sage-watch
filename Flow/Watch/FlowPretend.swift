#if targetEnvironment(simulator)
import Foundation

/// Only in the simulator, for the tests of the light mode: a lamp that does not exist, as slow as the real one behind its
/// switch. Switched on with "-flow.lamp answers", "slow" or "fails".
actor PretendWay: LampWay {
    /// nil: not asked for
    static let asked = UserDefaults.standard.string(forKey: "flow.lamp")
    /// the test's hands are slower than real ones: closes later, "-flow.away 60"
    static let away = UserDefaults.standard.double(forKey: "flow.away")

    private var state = LampState(on: false, level: 70, tint: LampPreset.start[0].tint)
    private let how: String
    private var woken = false

    init(_ how: String) { self.how = how }

    func read(until: Date) async throws -> LampReport {
        try await moment(woken ? LightDesign.lampLook : LightDesign.lampWakes)
        woken = true
        return LampReport(state: state)
    }

    func send(_ command: LampCommand, until: Date) async throws -> LampReport {
        try await moment(0.3)
        state = command.applied(to: state)
        return LampReport(state: state, proven: false)
    }

    func check(_ wish: LampState) async -> LampReport? {
        try? await Task.sleep(nanoseconds: UInt64(LightDesign.lampSays * 1e9))
        return LampReport(state: state)
    }

    private func moment(_ normal: Double) async throws {
        let time = how == "slow" ? LightDesign.lampSlow : how == "fails" ? LightDesign.lampFails : normal
        try await Task.sleep(nanoseconds: UInt64(time * 1e9))
        if how == "fails" { throw LampFault.noAnswer }
    }
}
#endif
