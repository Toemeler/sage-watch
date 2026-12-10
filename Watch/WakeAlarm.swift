import Foundation
import HealthKit
import WatchKit

/// Waking up, by night and after a nap (`WakePlan`). Runs inline on the probe's motion and heart feeds (the probe
/// keeps Sage running all the time).
///
/// Night: from 20:00 the watch looks for the moment you fall asleep (`OnsetDetector`, live, dated back) and plans the
/// wake `cycles` cycles later, 06:30 at the latest. In the window before it, the first light moment (`WakeRule`:
/// stirring, or the heart rate rising) wakes you, at the planned time at the latest. The lamp brightens over the
/// sunrise minutes up to the planned wake, and goes to full at once when the alarm goes earlier. No sleep found: the
/// window before 06:30.
///
/// Nap (from main): between 09:00 and 20:00 the watch notices when you fall asleep (still for 10 minutes and the
/// heart rate at least 3 bpm below the half hour before, so sitting still is not taken for sleep) and wakes you after
/// one cycle: at the first light moment 70-100 minutes after falling asleep, at 100 at the latest.
///
/// Vibration only (`AlarmPattern`). Stop: the Stop button (Apple's double tap presses it), a hard shake, or after
/// `ringMinutes`. Everything is in the watch's event log ("wake").
final class WakeAlarm: ObservableObject {
    static let shared = WakeAlarm()

    enum StopReason: String { case button, shake, timeout, test }
    enum Kind: String { case night, nap }

    @Published private(set) var ringing = false
    /// for the watch screen: "⏰ 06:30", "⏰ 05:58–06:28", "💤 15:10–15:40"
    @Published private(set) var status = ""
    @Published private(set) var plan = WakePlan.saved

    // the feeds and the detection (on `q`)
    private let q = DispatchQueue(label: "wake")
    private let lock = NSLock()
    private var acc = SecondAccumulator()           // under `lock` (motion arrives at 100 Hz on the probe's queue)
    private var ringingFeed = false                  // under `lock`
    private var shake = ShakeDetector()
    private var heart: [(Double, Double)] = []
    private var cycle = WakePlan.defaultCycle

    // night
    private var night: (arm: Date, latest: Date)?
    private var detector: OnsetDetector?
    private var rule: WakeRule?
    private var onset: Date?
    private var window: (opens: Date, closes: Date)?
    private var rang = false

    // nap
    private var napDetector: OnsetDetector?
    private var napRule: WakeRule?
    private var nap: (onset: Date, opens: Date, closes: Date)?
    private var napPause = Date.distantPast         // no new nap before this (after one, or after a false start)

    // main thread
    private var lightTimer: Timer?
    private var lastLevel = -1
    private var lightDone = false
    private var stopTimer: Timer?
    private var ringStart = Date()
    private var closesMain: Date?
    private var testing = false
    private var patternRun = 0

    private init() {
        cycle = UserDefaults.standard.double(forKey: Saved.cycle).nonZero ?? WakePlan.defaultCycle
    }

    private enum Saved {
        static let night = "wakeNight"          // [latest, onset (0: none), rang (0/1)]
        static let nap = "wakeNap"              // [onset, opens, closes]
        static let cycle = "wakeCycle"
    }

    // MARK: settings

    /// from the iPhone's application context (main thread)
    func setPlan(_ data: Data) {
        guard let p = WakePlan.decode(data), p != plan else { return }
        WakePlan.saved = p
        plan = p
        DataProbe.shared.log("wake", "plan: \(p.enabled ? "on" : "off"), \(p.cycles) cycles, latest \(Self.clock(p.latest)), window \(Int(p.window)) min, sunrise \(Int(p.sunrise)) min, \(AlarmPattern.named(p.pattern).name), naps \(p.naps ? "on" : "off")")
        q.async { self.night = nil }       // re-plan tonight with the new settings
    }

    /// start: learns the cycle length from Apple's last nights, starts the light timer (main thread)
    func start() {
        learnCycle()
        q.async { self.asleepSent = nil }      // a (re)started probe is awake until told otherwise
        guard lightTimer == nil else { return }
        lightTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    // MARK: feeds (called on the probe's queues)

    /// every motion sample (100 Hz): total acceleration in g. Summed into seconds right here; only whole seconds
    /// (and, while it rings, the samples for the shake) go on to the alarm's queue.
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

    func heartRate(t: Double, bpm: Double) {
        q.async {
            self.heart.append((t, bpm))
            if self.heart.count > 3000 { self.heart.removeFirst(self.heart.count - 3000) }
            self.detector?.addHeart(t: t, bpm: bpm)
            self.napDetector?.addHeart(t: t, bpm: bpm)
            if let reason = self.rule?.beat(t: t, bpm: bpm) { self.ring(.night, reason.rawValue) }
            if let reason = self.napRule?.beat(t: t, bpm: bpm) { self.ring(.nap, reason.rawValue) }
        }
    }

    private func setRingingFeed(_ on: Bool) {
        lock.lock(); ringingFeed = on; lock.unlock()
    }

    // MARK: each second (on q)

    private func second(_ s: MotionSecond) {
        let now = Date(timeIntervalSince1970: s.t)
        defer { updateAsleep(now) }
        let p = WakePlan.saved
        guard p.enabled else { return }
        prepareNight(now, p)
        if let n = night, now >= n.arm, !rang {
            if onset == nil, let o = detector?.add(s) { found(Date(timeIntervalSince1970: o), p) }
            // no sleep found by the window before the latest wake: that window
            if onset == nil, rule == nil, now >= n.latest.addingTimeInterval(-p.window * 60) {
                let w = p.wake(onset: nil, latest: n.latest, cycle: p.cycleMinutes ?? cycle)
                setWindow(w, onsetT: n.arm.timeIntervalSince1970)
                DataProbe.shared.log("wake", "no sleep found: window \(Self.clock(w.opens))–\(Self.clock(w.closes))")
            }
            if let reason = rule?.second(s) { ring(.night, reason.rawValue) }
        }
        napSecond(s, now, p)
    }

    // MARK: the night (on q)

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
        saveNight()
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

    private func saveNight() {
        guard let n = night else { return }
        UserDefaults.standard.set([n.latest.timeIntervalSince1970, onset?.timeIntervalSince1970 ?? 0, rang ? 1 : 0], forKey: Saved.night)
    }

    // MARK: naps (on q)

    private func napSecond(_ s: MotionSecond, _ now: Date, _ p: WakePlan) {
        // a nap in progress (also after a restart)
        if nap == nil, let saved = UserDefaults.standard.array(forKey: Saved.nap) as? [Double], saved.count == 3, saved[2] > s.t {
            startNap(Date(timeIntervalSince1970: saved[0]), restored: true)
        }
        if nap != nil {
            if let reason = napRule?.second(s) { ring(.nap, reason.rawValue) }
            return
        }
        guard p.napTime(now), now >= napPause, !ringingOnQ else { napDetector = nil; return }
        if napDetector == nil {
            napDetector = OnsetDetector()
            for (t, b) in heart { napDetector?.addHeart(t: t, bpm: b) }
        }
        guard let o = napDetector?.add(s) else { return }
        // sitting still is not sleep: the heart must have come down
        let before = heart.filter { $0.0 >= o - 1800 && $0.0 < o }.map(\.1)
        let during = heart.filter { $0.0 >= o }.map(\.1)
        if before.count >= 10, during.count >= 10, SleepParams.median(during) <= SleepParams.median(before) - 3 {
            startNap(Date(timeIntervalSince1970: o), restored: false)
        } else {
            napDetector = nil                         // look again, from now on
            DataProbe.shared.log("wake", "still since \(Self.clock(Date(timeIntervalSince1970: o))), heart not lower: not a nap")
        }
    }

    private func startNap(_ o: Date, restored: Bool) {
        let w = WakePlan.saved.napWindow(onset: o)
        nap = (o, w.opens, w.closes)
        var r = WakeRule(onset: o.timeIntervalSince1970, opens: w.opens.timeIntervalSince1970, closes: w.closes.timeIntervalSince1970)
        for (t, b) in heart { r.remember(t: t, bpm: b) }
        napRule = r
        napDetector = nil
        UserDefaults.standard.set([o.timeIntervalSince1970, w.opens.timeIntervalSince1970, w.closes.timeIntervalSince1970], forKey: Saved.nap)
        if !restored { DataProbe.shared.log("wake", "nap: asleep \(Self.clock(o)) -> wake \(Self.clock(w.opens))–\(Self.clock(w.closes))") }
        publish()
    }

    private func endNap() {
        nap = nil
        napRule = nil
        napPause = Date().addingTimeInterval(60 * 60)
        UserDefaults.standard.removeObject(forKey: Saved.nap)
    }

    private var ringingOnQ = false

    // MARK: night mode (on q)

    private var asleepSent: Bool?

    /// Tells the probe whether you sleep now, so it saves power (`DataProbe.setAsleep`): from the moment you fell
    /// asleep until the alarm (or the latest wake), and during a nap until its alarm.
    private func updateAsleep(_ now: Date) {
        var on = false
        if WakePlan.saved.enabled {
            if nap != nil {
                on = true
            } else if onset != nil, !rang, let n = night, now < n.latest {
                on = true
            }
        }
        guard on != asleepSent else { return }
        asleepSent = on
        DispatchQueue.main.async { DataProbe.shared.setAsleep(on) }
    }

    // MARK: status (on q)

    private func publish() {
        var text = ""
        let closes = window?.closes ?? night?.latest
        if WakePlan.saved.enabled {
            if let n = nap { text = "💤 \(Self.clock(n.opens))–\(Self.clock(n.closes))" }
            else if rang { text = "" }
            else if let w = window, onset != nil { text = "⏰ \(Self.clock(w.opens))–\(Self.clock(w.closes))" }
            else if let n = night { text = "⏰ \(Self.clock(n.latest))" }
        }
        DispatchQueue.main.async {
            self.status = text
            self.closesMain = closes
        }
    }

    // MARK: ringing

    private func ring(_ kind: Kind, _ why: String) {
        switch kind {
        case .night:
            guard !rang else { return }
            rang = true
            rule = nil
            saveNight()
        case .nap:
            guard nap != nil else { return }
            endNap()
        }
        ringingOnQ = true
        shake.reset()
        setRingingFeed(true)
        publish()
        DispatchQueue.main.async { self.begin(kind, why) }
    }

    private func begin(_ kind: Kind, _ why: String) {
        let p = WakePlan.saved
        DataProbe.shared.log("wake", "\(kind.rawValue) wake: \(why)")
        ringing = true
        ringStart = Date()
        if kind == .night || p.napLight {
            lightDone = kind == .night ? true : lightDone
            LampSwitch.shared.setLight(level: WakePlan.levels.to, kelvin: WakePlan.kelvins.to, note: "\(kind.rawValue) wake")
        }
        if p.vibrate { play(AlarmPattern.named(p.pattern), speed: 1, length: p.ringMinutes * 60) }
        stopTimer?.invalidate()
        stopTimer = Timer.scheduledTimer(withTimeInterval: p.ringMinutes * 60, repeats: false) { [weak self] _ in self?.stop(.timeout) }
    }

    /// stops the vibration (main thread); the lamp stays as it is
    func stop(_ reason: StopReason) {
        patternRun += 1
        guard ringing else { return }
        ringing = false
        stopTimer?.invalidate(); stopTimer = nil
        q.async { self.ringingOnQ = false }
        setRingingFeed(false)
        DataProbe.shared.log("wake", "stopped (\(reason.rawValue)) after \(Int(Date().timeIntervalSince(ringStart))) s")
        testing = false
    }

    // MARK: vibration (main thread)

    /// plays `pattern` for `length` seconds; `speed` > 1 runs through its phases faster (a preview), the gaps stay real
    private func play(_ pattern: AlarmPattern, speed: Double, length: Double) {
        patternRun += 1
        let run = patternRun
        let begin = Date()
        func burst() {
            guard patternRun == run else { return }
            let elapsed = Date().timeIntervalSince(begin)
            guard elapsed < length else { return }
            let phase = pattern.phase(at: elapsed * speed)
            for (offset, tap) in phase.taps {
                DispatchQueue.main.asyncAfter(deadline: .now() + offset) { [weak self] in
                    guard let self, self.patternRun == run else { return }
                    WKInterfaceDevice.current().play(Self.haptic(tap))
                }
            }
            let jitter = phase.jitter > 0 ? Double.random(in: -phase.jitter...phase.jitter) : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, phase.gap * (1 + jitter))) { burst() }
        }
        burst()
    }

    static func haptic(_ t: AlarmPattern.Tap) -> WKHapticType {
        switch t {
        case .click: return .click
        case .up: return .directionUp
        case .down: return .directionDown
        case .start: return .start
        case .stop: return .stop
        case .retry: return .retry
        case .success: return .success
        case .failure: return .failure
        case .notification: return .notification
        case .left: return .navigationLeftTurn
        case .right: return .navigationRightTurn
        }
    }

    /// a pattern for 12 s, its whole climb sped up (from the iPhone's list)
    func preview(_ id: String) {
        guard !ringing else { return }
        play(AlarmPattern.named(id), speed: 15, length: 12)
        DataProbe.shared.log("wake", "preview \(id)")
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

    /// the whole morning in a minute: sunrise over `seconds`, then the alarm for 30 s (main thread)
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
                    self.q.async { self.ringingOnQ = true; self.shake.reset() }
                    self.setRingingFeed(true)
                    let plan = WakePlan.saved
                    if plan.vibrate { self.play(AlarmPattern.named(plan.pattern), speed: 4, length: 30) }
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

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func clock(_ minutes: Double) -> String { String(format: "%02d:%02d", Int(minutes) / 60 % 24, Int(minutes) % 60) }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
