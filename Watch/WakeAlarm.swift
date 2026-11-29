import Foundation
import HealthKit
import WatchKit

/// The nightly wake-up (`WakePlan`): from 20:00 the watch looks for the moment you fall asleep (`OnsetDetector`,
/// live, dated back); then it plans the wake `cycles` cycles later (06:30 at the latest). In the window before that,
/// the first light moment (`WakeRule`: stirring, or the heart rate rising) wakes you, at the planned time at the
/// latest. The lamp brightens over the sunrise minutes up to the planned wake; when the alarm goes off earlier it
/// goes to full at once. No sleep found: the window before 06:30.
///
/// Stop: the Stop button (Apple's double tap presses it), a hard shake, or after `ringMinutes`. Everything is in the
/// watch's event log ("wake").
///
/// Runs inline on the probe's motion and heart feeds (the probe keeps Sage running all night).
final class WakeAlarm: ObservableObject {
    static let shared = WakeAlarm()

    enum StopReason: String { case button, shake, timeout, test }

    @Published private(set) var ringing = false
    /// for the watch screen: "⏰ 06:30" before sleep is found, "⏰ 05:58–06:28" after
    @Published private(set) var status = ""
    @Published private(set) var plan = WakePlan.saved

    // the feeds (on `q`)
    private let q = DispatchQueue(label: "wake")
    private var acc = SecondAccumulator()
    private var detector: OnsetDetector?
    private var rule: WakeRule?
    private var shake = ShakeDetector()
    private var heart: [(Double, Double)] = []
    private var night: (arm: Date, latest: Date)?
    private var onset: Date?
    private var window: (opens: Date, closes: Date)?
    private var rang = false
    private var cycle = WakePlan.defaultCycle
    private var ringingQ = false

    // main thread
    private var lightTimer: Timer?
    private var lastLevel = -1
    private var lightDone = false
    private var patternTimer: Timer?
    private var stopTimer: Timer?
    private var ringStart = Date()
    private var closesMain: Date?
    private var testing = false

    private init() {
        cycle = UserDefaults.standard.double(forKey: Saved.cycle).nonZero ?? WakePlan.defaultCycle
    }

    private enum Saved {
        static let night = "wakeNight"          // [latest, onset (0: none), rang (0/1)]
        static let cycle = "wakeCycle"
    }

    // MARK: settings

    /// from the iPhone's application context (main thread)
    func setPlan(_ data: Data) {
        guard let p = WakePlan.decode(data), p != plan else { return }
        WakePlan.saved = p
        plan = p
        DataProbe.shared.log("wake", "plan: \(p.enabled ? "on" : "off"), \(p.cycles) cycles, latest \(Self.clock(p.latest)), window \(Int(p.window)) min, sunrise \(Int(p.sunrise)) min")
        q.async { self.night = nil }       // re-plan tonight with the new settings
    }

    /// start: learns the cycle length from Apple's last nights, starts the light timer (main thread)
    func start() {
        learnCycle()
        guard lightTimer == nil else { return }
        lightTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    // MARK: feeds (called on the probe's queues)

    /// every motion sample (100 Hz): total acceleration in g. Summed into seconds right here; only whole seconds
    /// (and, while it rings, the samples for the shake) go on to the alarm's queue.
    private let lock = NSLock()
    private var ringingFeed = false
    func motion(t: Double, x: Double, y: Double, z: Double) {
        lock.lock()
        let s = acc.add(t: t, x: x, y: y, z: z)
        let r = ringingFeed
        lock.unlock()
        if r {
            let m = (x * x + y * y + z * z).squareRoot()
            q.async { if self.shake.add(t: t, magnitude: m) { DispatchQueue.main.async { self.stop(.shake) } } }
        }
        if let s { q.async { self.second(s) } }
    }

    private func setRingingFeed(_ on: Bool) {
        lock.lock(); ringingFeed = on; lock.unlock()
    }

    func heartRate(t: Double, bpm: Double) {
        q.async {
            self.heart.append((t, bpm))
            if self.heart.count > 3000 { self.heart.removeFirst(self.heart.count - 3000) }
            self.detector?.addHeart(t: t, bpm: bpm)
            if let reason = self.rule?.beat(t: t, bpm: bpm) { self.ring(reason.rawValue) }
        }
    }

    // MARK: the night (on q)

    private func second(_ s: MotionSecond) {
        let now = Date(timeIntervalSince1970: s.t)
        let p = WakePlan.saved
        guard p.enabled else { return }
        prepareNight(now, p)
        guard let n = night, now >= n.arm, !rang else { return }
        if onset == nil, let o = detector?.add(s) { found(Date(timeIntervalSince1970: o), p) }
        // no sleep found by the window before the latest wake: that window
        if onset == nil, rule == nil, now >= n.latest.addingTimeInterval(-p.window * 60) {
            let w = p.wake(onset: nil, latest: n.latest, cycle: p.cycleMinutes ?? cycle)
            setWindow(w, onsetT: n.arm.timeIntervalSince1970)
            DataProbe.shared.log("wake", "no sleep found: window \(Self.clock(w.opens))–\(Self.clock(w.closes))")
        }
        if let reason = rule?.second(s) { ring(reason.rawValue) }
    }

    private func prepareNight(_ now: Date, _ p: WakePlan) {
        let n = p.night(at: now)
        guard night?.latest != n.latest else { return }
        night = n
        detector = OnsetDetector()
        for (t, b) in heart { detector?.addHeart(t: t, bpm: b) }
        rule = nil; window = nil; onset = nil; rang = false
        // the same night after a restart: keep what was found
        if let saved = UserDefaults.standard.array(forKey: Saved.night) as? [Double], saved.count == 3, saved[0] == n.latest.timeIntervalSince1970 {
            rang = saved[2] == 1
            if saved[1] > 0 { found(Date(timeIntervalSince1970: saved[1]), p, restored: true) }
        }
        publish()
    }

    private func found(_ o: Date, _ p: WakePlan, restored: Bool = false) {
        guard let n = night else { return }
        onset = o
        let c = p.cycleMinutes ?? cycle
        let w = p.wake(onset: o, latest: n.latest, cycle: c)
        setWindow(w, onsetT: o.timeIntervalSince1970)
        save()
        if !restored {
            DataProbe.shared.log("wake", "asleep \(Self.clock(o)): \(p.cycles) × \(Int(c)) min -> wake \(Self.clock(w.opens))–\(Self.clock(w.closes))")
        }
    }

    private func setWindow(_ w: (opens: Date, closes: Date), onsetT: Double) {
        window = w
        var r = WakeRule(onset: onsetT, opens: w.opens.timeIntervalSince1970, closes: w.closes.timeIntervalSince1970)
        for (t, b) in heart { r.remember(t: t, bpm: b) }
        rule = r
        publish()
    }

    private func save() {
        guard let n = night else { return }
        UserDefaults.standard.set([n.latest.timeIntervalSince1970, onset?.timeIntervalSince1970 ?? 0, rang ? 1 : 0], forKey: Saved.night)
    }

    private func publish() {
        let text: String
        let closes = window?.closes ?? night?.latest
        if !WakePlan.saved.enabled { text = "" }
        else if rang { text = "" }
        else if let w = window, onset != nil { text = "⏰ \(Self.clock(w.opens))–\(Self.clock(w.closes))" }
        else if let n = night { text = "⏰ \(Self.clock(n.latest))" }
        else { text = "" }
        DispatchQueue.main.async {
            self.status = text
            self.closesMain = closes
        }
    }

    // MARK: ringing

    private func ring(_ why: String) {
        guard !rang else { return }
        rang = true
        rule = nil
        ringingQ = true
        shake.reset()
        setRingingFeed(true)
        save()
        publish()
        DispatchQueue.main.async { self.begin(why) }
    }

    private func begin(_ why: String) {
        let p = WakePlan.saved
        DataProbe.shared.log("wake", "wake: \(why)")
        ringing = true
        ringStart = Date()
        // the light: full now (it may have been part-way up the sunrise)
        lightDone = true
        LampSwitch.shared.setLight(level: WakePlan.levels.to, kelvin: WakePlan.kelvins.to, note: "wake")
        if p.vibrate { startPattern() }
        stopTimer?.invalidate()
        stopTimer = Timer.scheduledTimer(withTimeInterval: p.ringMinutes * 60, repeats: false) { [weak self] _ in self?.stop(.timeout) }
    }

    /// stops the vibration (main thread); the lamp stays on
    func stop(_ reason: StopReason) {
        guard ringing else { return }
        ringing = false
        patternTimer?.invalidate(); patternTimer = nil
        stopTimer?.invalidate(); stopTimer = nil
        q.async { self.ringingQ = false }
        setRingingFeed(false)
        DataProbe.shared.log("wake", "stopped (\(reason.rawValue)) after \(Int(Date().timeIntervalSince(ringStart))) s")
        if testing { testing = false }
    }

    /// taps every 2.5 s, from soft to strong over 2 minutes
    private func startPattern() {
        patternTimer?.invalidate()
        let begin = Date()
        let pulse = {
            let s = Date().timeIntervalSince(begin)
            let type: WKHapticType = s < 30 ? .click : s < 60 ? .directionUp : s < 120 ? .start : .notification
            WKInterfaceDevice.current().play(type)
        }
        pulse()
        patternTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { _ in pulse() }
    }

    // MARK: the sunrise (main thread, every 20 s)

    private func tick() {
        let p = WakePlan.saved
        guard p.enabled, !testing else { return }
        guard let closes = closesMain else { return }
        let now = Date()
        // a new night: the light may run again
        if now < closes.addingTimeInterval(-p.sunrise * 60) { lightDone = false; lastLevel = -1; return }
        guard !lightDone, let l = p.light(at: now, closes: closes) else { return }
        guard abs(l.level - lastLevel) >= 2 || lastLevel < 0 else { return }
        lastLevel = l.level
        LampSwitch.shared.setLight(level: l.level, kelvin: l.kelvin, note: "sunrise")
        if l.level >= WakePlan.levels.to { lightDone = true }
    }

    // MARK: test from the iPhone

    /// the whole morning in a minute: sunrise over `seconds`, then the alarm (main thread)
    func test(seconds: Double) {
        guard !ringing else { return }
        testing = true
        DataProbe.shared.log("wake", "test: sunrise \(Int(seconds)) s, then the alarm")
        let steps = 6
        for k in 0...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds * Double(k) / Double(steps)) {
                guard self.testing else { return }
                let p = Double(k) / Double(steps)
                let level = Int(Double(WakePlan.levels.from) + Double(WakePlan.levels.to - WakePlan.levels.from) * p * p)
                let kelvin = Int(Double(WakePlan.kelvins.from) + Double(WakePlan.kelvins.to - WakePlan.kelvins.from) * p)
                LampSwitch.shared.setLight(level: level, kelvin: kelvin / 100 * 100, note: "test sunrise")
                if k == steps {
                    self.ringing = true
                    self.ringStart = Date()
                    self.q.async { self.ringingQ = true; self.shake.reset() }
                    self.setRingingFeed(true)
                    if WakePlan.saved.vibrate { self.startPattern() }
                    self.stopTimer?.invalidate()
                    self.stopTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in self?.stop(.test) }
                }
            }
        }
    }

    // MARK: cycle length from Apple's last nights

    private func learnCycle() {
        guard HKHealthStore.isHealthDataAvailable(), let type = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) else { return }
        let from = Date().addingTimeInterval(-14 * 86_400)
        let pred = HKQuery.predicateForSamples(withStart: from, end: Date())
        let query = HKSampleQuery(sampleType: type, predicate: pred, limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
            let names: [Int: String] = [0: "inbed", 1: "asleep", 2: "awake", 3: "core", 4: "deep", 5: "rem"]
            let stages = (samples as? [HKCategorySample] ?? []).map {
                (start: $0.startDate.timeIntervalSince1970, end: $0.endDate.timeIntervalSince1970, stage: names[$0.value] ?? "asleep")
            }
            guard let m = WakePlan.cycleMinutes(stages: stages) else { return }
            UserDefaults.standard.set(m, forKey: Saved.cycle)
            self.q.async { self.cycle = m }
            DispatchQueue.main.async { DataProbe.shared.log("wake", "cycle length from your nights: \(Int(m)) min") }
        }
        HKHealthStore().execute(query)
    }

    /// the cycle length used tonight (minutes)
    var cycleMinutes: Double { WakePlan.saved.cycleMinutes ?? (UserDefaults.standard.double(forKey: Saved.cycle).nonZero ?? WakePlan.defaultCycle) }

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func clock(_ minutes: Double) -> String { String(format: "%02d:%02d", Int(minutes) / 60 % 24, Int(minutes) % 60) }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
