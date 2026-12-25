import Foundation
import HealthKit

/// Keeps the face on screen, the same way build 174 of Sage does it: a Mind & Body workout session that never pauses,
/// starts again when it ends, and is taken back after a relaunch.
/// Nothing is recorded: no data source, nothing is read, and the workout is discarded instead of saved.
final class FlowSession: NSObject, HKWorkoutSessionDelegate {
    static let shared = FlowSession()

    private let store = HKHealthStore()
    private var session: HKWorkoutSession?      // main thread, like everything below
    private var builder: HKLiveWorkoutBuilder?
    private var watchdog: Timer?
    private var allowed = false
    private var asked = false
    private var recovering = false
    /// another app has taken over the workout: wait until this app comes to the front again
    private var givenAway = false

    static func configuration() -> HKWorkoutConfiguration {
        let c = HKWorkoutConfiguration()
        c.activityType = .mindAndBody
        c.locationType = .indoor
        return c
    }

    /// the app is in front
    func start() {
        #if targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "flow.noWorkout") { return }
        #endif
        givenAway = false
        guard HKHealthStore.isHealthDataAvailable() else { return }
        if watchdog == nil {
            let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.keepAlive() }
            RunLoop.main.add(t, forMode: .common)
            watchdog = t
        }
        if asked {
            keepAlive()
            return
        }
        asked = true
        let types: Set<HKSampleType> = [HKObjectType.workoutType()]
        store.requestAuthorization(toShare: types, read: nil) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.allowed = true
                self?.keepAlive()
            }
        }
    }

    /// watchOS relaunched the app while its workout session was still running: take it back
    func recover() {
        recovering = true
        store.recoverActiveWorkoutSession { [weak self] found, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.recovering = false
                if let found { self.adopt(found) }
                self.start()
            }
        }
    }

    private func keepAlive() {
        guard allowed, !recovering, !givenAway, session == nil else { return }
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: Self.configuration())
            adopt(s)
            let now = Date()
            s.startActivity(with: now)
            builder?.beginCollection(withStart: now) { _, _ in }
        } catch {
            session = nil
            builder = nil
        }
    }

    private func adopt(_ s: HKWorkoutSession) {
        s.delegate = self
        session = s
        builder = s.associatedWorkoutBuilder()
    }

    // MARK: called by HealthKit on its own queue

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .paused {
            workoutSession.resume()
            return
        }
        guard toState == .ended else { return }
        DispatchQueue.main.async {
            guard self.session === workoutSession else { return }
            let b = self.builder
            self.session = nil
            self.builder = nil
            b?.endCollection(withEnd: date) { _, _ in b?.discardWorkout() }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let other = (error as? HKError)?.code == .errorAnotherWorkoutSessionStarted
        DispatchQueue.main.async {
            if other { self.givenAway = true }
            guard self.session === workoutSession else { return }
            workoutSession.end()
            self.session = nil
            self.builder = nil
        }
    }
}
