import Foundation
import CoreLocation
import CoreMotion
import HealthKit
import WatchConnectivity
import WatchKit

/// Data lab (test build): records what the watch can measure and sends it to the iPhone.
///
/// - files (ProbeFormat streams, 10-minute chunks through `Outbox`): device motion 50 Hz, barometer, pedometer,
///   motion activity, a GPS fix every 1-3 minutes, every Health sample the watch holds (24 h back, then live),
///   heartbeat intervals, and the watch's own status;
/// - a snapshot of the newest values once a second over `sendMessage`, only while the iPhone app is open and asks
///   for it (`ProbeLink.live`).
///
/// Asleep (`setAsleep`, from WakeAlarm: falling asleep until the alarm) it saves power: the accelerometer alone at
/// 50 Hz instead of device motion (no gyroscope), no GPS, no barometer.
///
/// A Mind & Body workout session keeps the app running in the background; the workout is discarded when the probe stops, so nothing is saved to Health.
/// Switched on the watch or from the iPhone.
final class DataProbe: NSObject, ObservableObject, CLLocationManagerDelegate, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = DataProbe()

    @Published private(set) var running = false
    /// the workout session that keeps the probe alive is running
    @Published private(set) var sessionRunning = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var totalLines = 0
    @Published private(set) var streamLines: [String: Int] = [:]
    @Published private(set) var sentSnapshots = 0
    /// what is not available on this watch, and errors (newest last)
    @Published private(set) var notes: [String] = []
    /// when each source last delivered (unix s), by stream name, "hk.<type>", "heart"; refreshed once a second
    @Published private(set) var lastSeen: [String: Double] = [:]
    /// the newest gesture (gesture lab), and how many so far
    @Published private(set) var lastGesture: GestureHit?
    @Published private(set) var gestureCount = 0
    /// night mode: you are asleep (WakeAlarm), so only the accelerometer, the heart rate and Health record
    @Published private(set) var asleep = false

    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Probe", isDirectory: true)
    }

    private let queue = DispatchQueue(label: "sage.probe", qos: .utility)
    private lazy var opQueue: OperationQueue = {
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        q.name = "sage.probe.ops"
        return q
    }()

    private let motion = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let pedometer = CMPedometer()
    private let activityManager = CMMotionActivityManager()
    private var location: CLLocationManager?       // main thread
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?           // main thread
    private var builder: HKLiveWorkoutBuilder?
    private var healthQueries: [HKQuery] = []        // main thread
    private var statusTimer: Timer?                  // main thread
    private var snapshotTimer: DispatchSourceTimer?
    private var locationTimer: Timer?                // main thread
    private var lastFixRequest = Date.distantPast    // main thread
    private var moving = false                       // main thread: walking, running, cycling or driving

    // owned by queue
    private var segment: String?
    private var directory: URL?
    private var files: [String: RotatingCSV] = [:]
    private var counts: [String: Int] = [:]
    private var lineCount = 0
    private var latest: [String: Any] = [:]
    private var wave: [Float] = []
    private var bootOffset: TimeInterval = 0
    private var motionSamples = 0
    private var snapshotTicks = 0
    /// snapshots go to the iPhone until then (unix s): its app is open and pinged (`ProbeLink.live`)
    private var liveUntil: Double = 0
    private var units: [HKQuantityType: HKUnit] = [:]
    private var seenSeries = Set<UUID>()
    private var seen: [String: Double] = [:]
    private let gestures = GestureDetector()
    /// the watch is worn so that x points to the elbow: samples are turned for the gesture detector
    private var turnSamples = false
    private var recentGestures: [String] = []
    /// the last ~12 s at 100 Hz, in the detector's frame: written around every detection and every "missed"
    private var gestureBuffer: [GestureSample] = []

    /// the system's own 50 Hz accelerometer log (kept 3 days, also while the app is not running): fills gaps
    private let sensorRecorder = CMSensorRecorder()
    /// Health backfill starts here (main thread, set at start)
    private var healthFrom = Date().addingTimeInterval(-86_400)

    private enum Saved {
        /// the last moment the probe surely recorded motion (unix s), every 5 s
        static let covered = "probe.coveredUntil"
    }

    private override init() {
        super.init()
    }

    // MARK: start / stop (main thread)

    /// `recovered`: a session watchOS handed back after relaunching the app in the middle of a run
    func start(recovered: HKWorkoutSession? = nil) {
        guard !running else { return }
        // a recovery in flight decides itself (a second workout session would fail)
        if recovered == nil && recovering { return }
        let now = Date()
        let id = ProbeFormat.segmentPrefix + RecordingFormat.segmentID(for: now)
        let dir = Self.root.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Outbox.shared.shipLeftovers(in: Self.root, except: id)
        let offset = now.timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        let device = WKInterfaceDevice.current()
        let towardsHand = (device.wristLocation == .left && device.crownOrientation == .right)
            || (device.wristLocation == .right && device.crownOrientation == .left)
        let quick = Self.quickPinch(LampSwitch.shared.kinds)
        LampSwitch.shared.probeDirect()
        LampSwitch.shared.keepFresh()
        WakeAlarm.shared.start()
        queue.async {
            self.turnSamples = !towardsHand
            self.gestures.quickPinch2 = quick
            self.segment = id
            self.directory = dir
            self.files = [:]
            self.counts = [:]
            self.lineCount = 0
            self.latest = [:]
            self.wave = []
            self.motionSamples = 0
            self.seenSeries = []
            self.seen = [:]
            self.bootOffset = offset
        }
        notes = []
        running = true
        startedAt = now
        writeMeta(segment: id, start: now, end: nil)

        // what was missed while the app was not running
        let nowT = now.timeIntervalSince1970
        let covered = UserDefaults.standard.object(forKey: Saved.covered) as? Double
        let backfillFrom = max(nowT - 7 * 86_400, min(nowT - 86_400, (covered ?? nowT) - 3600))
        healthFrom = Date(timeIntervalSince1970: backfillFrom)
        event("start", recovered != nil ? "recovered workout" : "launch")
        if let c = covered, nowT - c > 10 {
            event("gap", "no data for \(Int(nowT - c)) s since \(RecordingFormat.unix(c))")
            fillGap(from: c, to: nowT)
        }
        startSensorRecorder()

        startMotion()
        startAltimeter()
        startPedometer(since: now)
        startActivity()
        startLocation()
        // Health access first: the workout session needs it
        startHealth(since: now, recovered: recovered)
        startTimers()
    }

    /// watchOS relaunched the app while its workout session was still running: take it back
    private var recovering = false

    func recover() {
        recovering = true
        store.recoverActiveWorkoutSession { [weak self] recovered, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.recovering = false
                if self.running {
                    if let s = recovered, self.session == nil { self.adopt(s, start: Date()) }
                    return
                }
                if let s = recovered {
                    self.start(recovered: s)
                } else {
                    self.start()
                }
            }
        }
    }

    func stop() {
        guard running else { return }
        endSession()
        motion.stopDeviceMotionUpdates()
        motion.stopAccelerometerUpdates()
        asleep = false
        altimeter.stopRelativeAltitudeUpdates()
        pedometer.stopUpdates()
        pedometer.stopEventUpdates()
        activityManager.stopActivityUpdates()
        stopLocation()
        location = nil
        for q in healthQueries { store.stop(q) }
        healthQueries = []
        statusTimer?.invalidate()
        statusTimer = nil
        snapshotTimer?.cancel()
        snapshotTimer = nil
        let since = startedAt ?? Date()
        queue.async {
            for f in self.files.values { f.close() }
            self.files = [:]
            let id = self.segment
            self.segment = nil
            if let id { DispatchQueue.main.async { self.writeMeta(segment: id, start: since, end: Date()) } }
        }
        running = false
        startedAt = nil
    }

    /// closes the open chunks so everything so far goes to the iPhone now; the probe carries on in new chunks
    func shipOpenChunks() {
        queue.async { for f in self.files.values { f.close() } }
        Outbox.shared.resendAll()
    }

    /// a command from the iPhone's Lab tab (main thread); the reply says whether the probe runs
    func handle(_ command: String) -> [String: Any] {
        switch command {
        case ProbeLink.start: start()
        case ProbeLink.stop: break         // always on, like a workout app
        case ProbeLink.ship: shipOpenChunks()
        case ProbeLink.live:
            let until = Date().timeIntervalSince1970 + ProbeLink.liveFor
            queue.async { self.liveUntil = until }
        default:
            if command.hasPrefix(ProbeLink.missedPrefix) {
                let kind = String(command.dropFirst(ProbeLink.missedPrefix.count))
                queue.async { self.missed(kind) }
            }
        }
        var reply: [String: Any] = [ProbeLink.runningKey: running]
        if let s = startedAt { reply[ProbeLink.sinceKey] = s.timeIntervalSince1970 }
        return reply
    }

    // MARK: writing (queue)

    private func write(_ stream: String, _ line: String, at t: Double) {
        guard let id = segment, let dir = directory else { return }
        let file: RotatingCSV
        if let f = files[stream] {
            file = f
        } else {
            file = RotatingCSV(directory: dir, prefix: stream, header: ProbeFormat.header(of: stream),
                               period: ProbeFormat.chunkSeconds, segment: id)
            files[stream] = file
        }
        file.append(line, at: t)
        seen[stream] = Date().timeIntervalSince1970
        counts[stream, default: 0] += 1
        lineCount += 1
    }

    /// the lamp gestures changed (main thread): pinch x2 is decided at once while it switches the lamp and x3 does not
    func lampKindsChanged(_ kinds: Set<GestureKind>) {
        let quick = Self.quickPinch(kinds)
        queue.async { self.gestures.quickPinch2 = quick }
    }

    private static func quickPinch(_ kinds: Set<GestureKind>) -> Bool {
        kinds.contains(.pinch2) && !kinds.contains(.pinch3)
    }

    /// one line in the event log, from outside the probe (the lamp switch); any thread
    func log(_ kind: String, _ detail: String) { event(kind, detail) }

    /// one line in the event log (launches, recoveries, session restarts, gaps); any thread
    private func event(_ kind: String, _ detail: String) {
        let t = Date().timeIntervalSince1970
        let line = "\(RecordingFormat.unix(t)),\(kind),\(ProbeFormat.field(detail))"
        queue.async {
            self.write(ProbeFormat.events, line, at: t)
            self.files[ProbeFormat.events]?.flush()
        }
    }

    // MARK: gaps (the app was not running)

    /// keeps the system recording the accelerometer for the next 12 h (renewed every hour)
    private func startSensorRecorder() {
        guard CMSensorRecorder.isAccelerometerRecordingAvailable() else {
            note("Background accelerometer: not available")
            return
        }
        sensorRecorder.recordAccelerometer(forDuration: 12 * 3600)
    }

    /// Writes what the system recorded between `from` and `to`: its accelerometer log (50 Hz) and the motion
    /// activity history. The accelerometer log arrives a few minutes late, so it is read 4 min after the start.
    private func fillGap(from: Double, to: Double) {
        let start = max(from, to - 3 * 86_400)
        if CMMotionActivityManager.isActivityAvailable() {
            activityManager.queryActivityStarting(from: Date(timeIntervalSince1970: start), to: Date(timeIntervalSince1970: to),
                                                  to: opQueue) { [weak self] list, _ in
                guard let self, let list else { return }
                for a in list {
                    let flags: [Bool] = [a.stationary, a.walking, a.running, a.cycling, a.automotive, a.unknown]
                    let line = "\(RecordingFormat.unix(a.startDate)),\(flags.map { $0 ? "1" : "0" }.joined(separator: ",")),\(a.confidence.rawValue)"
                    self.write(ProbeFormat.activity, line, at: Date().timeIntervalSince1970)
                }
                self.event("gap_activity", "\(list.count) activity changes")
            }
        }
        guard CMSensorRecorder.isAccelerometerRecordingAvailable() else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 240) { [weak self] in
            self?.readRecordedAccelerometer(from: start, to: to)
        }
    }

    /// runs on a background queue: the recorder's log in 12 h pieces (its limit per query)
    private func readRecordedAccelerometer(from: Double, to: Double) {
        var t0 = from
        var total = 0
        while t0 < to {
            let t1 = min(to, t0 + 12 * 3600)
            if let list = sensorRecorder.accelerometerData(from: Date(timeIntervalSince1970: t0), to: Date(timeIntervalSince1970: t1)) {
                var batch: [String] = []
                batch.reserveCapacity(2000)
                for case let d as CMRecordedAccelerometerData in list {
                    let a = d.acceleration
                    batch.append("\(RecordingFormat.unix(d.startDate)),\(Self.f(a.x)),\(Self.f(a.y)),\(Self.f(a.z))")
                    if batch.count >= 2000 {
                        let lines = batch
                        batch.removeAll(keepingCapacity: true)
                        total += lines.count
                        queue.async { self.writeLines(ProbeFormat.gapAccel, lines) }
                    }
                }
                if !batch.isEmpty {
                    let lines = batch
                    total += lines.count
                    queue.async { self.writeLines(ProbeFormat.gapAccel, lines) }
                }
            }
            t0 = t1
        }
        event("gap_accelerometer", "\(total) samples from \(RecordingFormat.unix(from)) to \(RecordingFormat.unix(to))")
    }

    /// runs on queue; the chunk rotates by the moment of writing (old samples must not open a chunk each)
    private func writeLines(_ stream: String, _ lines: [String]) {
        let now = Date().timeIntervalSince1970
        for l in lines { write(stream, l, at: now) }
    }

    private func note(_ text: String) {
        DispatchQueue.main.async {
            if !self.notes.contains(text) { self.notes.append(text) }
        }
    }

    private func unixTime(_ logTimestamp: TimeInterval) -> Double {
        RecordingFormat.unixTime(logTimestamp: logTimestamp, bootOffset: bootOffset)
    }

    private static func f(_ v: Double) -> String { String(format: "%.5f", v) }
    private static func opt(_ v: Double?, _ format: String = "%.3f") -> String { v.map { String(format: format, $0) } ?? "" }

    // MARK: night mode (main thread)

    /// Asleep (WakeAlarm: from the moment you fell asleep until the alarm, by night and after a nap): the
    /// accelerometer alone instead of device motion (the gyroscope is the motion sensor that costs the most), no GPS,
    /// no barometer. The heart rate, Health and the alarm carry on. The lamp gestures need device motion, so they
    /// are off meanwhile; the lamp button and the complication still work.
    func setAsleep(_ on: Bool) {
        guard running, on != asleep else { return }
        asleep = on
        event("power", on ? "asleep: accelerometer only, no GPS or barometer" : "awake: all sensors")
        if on {
            motion.stopDeviceMotionUpdates()
            altimeter.stopRelativeAltitudeUpdates()
            stopLocation()
            startAccelerometer()
        } else {
            motion.stopAccelerometerUpdates()
            startMotion()
            startAltimeter()
            startLocation()
        }
    }

    private func startAccelerometer() {
        guard motion.isAccelerometerAvailable else {
            note("Accelerometer: not available")
            return
        }
        motion.accelerometerUpdateInterval = 1.0 / 50
        motion.startAccelerometerUpdates(to: opQueue) { [weak self] data, error in
            guard let self else { return }
            if let error { self.note("Accelerometer: \(error.localizedDescription)"); return }
            guard let d = data else { return }
            self.handleAccel(d)
        }
    }

    /// runs on queue: total acceleration (g), as the system's own accelerometer log records it
    private func handleAccel(_ d: CMAccelerometerData) {
        let t = unixTime(d.timestamp)
        let a = d.acceleration
        WakeAlarm.shared.motion(t: t, x: a.x, y: a.y, z: a.z)
        write(ProbeFormat.accel, "\(RecordingFormat.unix(t)),\(Self.f(a.x)),\(Self.f(a.y)),\(Self.f(a.z))", at: t)
        let magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        wave.append(Float(magnitude))
        if wave.count > 200 { wave.removeFirst(wave.count - 200) }
        latest["motion.|a| g"] = magnitude
    }

    // MARK: motion

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else {
            note("Device motion: not available")
            return
        }
        motion.deviceMotionUpdateInterval = 1.0 / 100      // 100 Hz for the gestures; the file keeps every 2nd (50 Hz)
        // no magnetometer: nothing uses the compass heading, and the magnetic frame keeps one more sensor running
        motion.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: opQueue) { [weak self] data, error in
            guard let self else { return }
            if let error { self.note("Device motion: \(error.localizedDescription)"); return }
            guard let d = data else { return }
            self.handleMotion(d)
        }
    }

    /// runs on queue
    private func handleMotion(_ d: CMDeviceMotion) {
        motionSamples += 1
        if motionSamples % 6000 == 0 {
            bootOffset = Date().timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime
        }
        let t = unixTime(d.timestamp)
        let a = d.userAcceleration, g = d.gravity, r = d.rotationRate

        var sample = GestureSample(t: t, ax: a.x, ay: a.y, az: a.z, gx: g.x, gy: g.y, gz: g.z, rx: r.x, ry: r.y, rz: r.z)
        if turnSamples { sample = sample.turned() }
        gestureBuffer.append(sample)
        if gestureBuffer.count > 1500 { gestureBuffer.removeFirst(gestureBuffer.count - 1200) }
        if let hit = gestures.feed(sample) { gestureFired(hit) }
        WakeAlarm.shared.motion(t: t, x: a.x + g.x, y: a.y + g.y, z: a.z + g.z)
        guard motionSamples % 2 == 0 else { return }       // the file and the snapshot: 50 Hz
        let q = d.attitude.quaternion
        let m = d.magneticField
        var parts: [String] = [RecordingFormat.unix(t)]
        parts.reserveCapacity(22)
        for v in [a.x, a.y, a.z, g.x, g.y, g.z, r.x, r.y, r.z, q.w, q.x, q.y, q.z,
                  d.attitude.roll, d.attitude.pitch, d.attitude.yaw] {
            parts.append(Self.f(v))
        }
        parts.append(String(format: "%.1f", d.heading))
        parts.append(String(format: "%.2f", m.field.x))
        parts.append(String(format: "%.2f", m.field.y))
        parts.append(String(format: "%.2f", m.field.z))
        parts.append(String(Int(m.accuracy.rawValue)))
        write(ProbeFormat.motion, parts.joined(separator: ","), at: t)

        let tx = a.x + g.x, ty = a.y + g.y, tz = a.z + g.z
        let magnitude = (tx * tx + ty * ty + tz * tz).squareRoot()
        wave.append(Float(magnitude))
        if wave.count > 200 { wave.removeFirst(wave.count - 200) }
        if motionSamples % 10 == 0 {
            latest["motion.|a| g"] = magnitude
            latest["motion.user ax"] = a.x
            latest["motion.user ay"] = a.y
            latest["motion.user az"] = a.z
            latest["motion.gravity x"] = g.x
            latest["motion.gravity y"] = g.y
            latest["motion.gravity z"] = g.z
            latest["motion.rotation x"] = r.x
            latest["motion.rotation y"] = r.y
            latest["motion.rotation z"] = r.z
            latest["motion.roll"] = d.attitude.roll
            latest["motion.pitch"] = d.attitude.pitch
            latest["motion.yaw"] = d.attitude.yaw
            latest["motion.heading"] = d.heading
            latest["motion.magnetic x"] = m.field.x
            latest["motion.magnetic y"] = m.field.y
            latest["motion.magnetic z"] = m.field.z
            latest["motion.magnetic accuracy"] = Double(m.accuracy.rawValue)
        }
    }

    // MARK: gestures (gesture lab)

    /// the iPhone says: I did this gesture and nothing fired; keep what the sensors saw (runs on queue)
    private func missed(_ kind: String) {
        event("gesture missed", kind)
        writeSnippet("missed:\(kind)", seconds: 12)
    }

    /// the last `seconds` of 100 Hz motion into the gesture stream, labeled (runs on queue)
    private func writeSnippet(_ label: String, seconds: Double) {
        guard let end = gestureBuffer.last?.t else { return }
        let lines = gestureBuffer.filter { $0.t >= end - seconds }.map { s in
            [RecordingFormat.unix(s.t), label] + [s.ax, s.ay, s.az, s.gx, s.gy, s.gz, s.rx, s.ry, s.rz].map { Self.f($0) }
        }
        for parts in lines { write(ProbeFormat.gesture, parts.joined(separator: ","), at: end) }
        files[ProbeFormat.gesture]?.flush()
    }

    /// Apple's double tap (finger pinch) reached the app's button (main thread)
    func systemDoubleTap() {
        let hit = GestureHit(kind: .systemDoubleTap, t: Date().timeIntervalSince1970, score: 1)
        queue.async { self.gestureFired(hit) }
    }

    /// runs on queue: log it, show it, switch the lamp if it is a lamp gesture, tell the iPhone at once
    private func gestureFired(_ hit: GestureHit) {
        recentGestures.append(hit.code)
        if recentGestures.count > 30 { recentGestures.removeFirst(recentGestures.count - 30) }
        latest["gesture.last"] = hit.kind.title
        event("gesture", "\(hit.kind.rawValue) score \(String(format: "%.2f", hit.score))")
        writeSnippet("hit:\(hit.kind.rawValue)", seconds: 4)
        let codes = recentGestures
        let live = Date().timeIntervalSince1970 < liveUntil
        DispatchQueue.main.async {
            self.lastGesture = hit
            self.gestureCount += 1
            if LampSwitch.shared.kinds.contains(hit.kind) { LampSwitch.shared.toggle(from: hit.kind) }   // silent
            // the gesture lab on the iPhone: only while its app is open
            guard live, WCSession.isSupported() else { return }
            let s = WCSession.default
            guard s.activationState == .activated, s.isReachable else { return }
            s.sendMessage([ProbeLink.gesturesKey: codes], replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: barometer, pedometer, activity

    private func startAltimeter() {
        if CMAltimeter.isRelativeAltitudeAvailable() {
            altimeter.startRelativeAltitudeUpdates(to: opQueue) { [weak self] data, error in
                guard let self else { return }
                if let error { self.note("Barometer: \(error.localizedDescription)"); return }
                guard let d = data else { return }
                let t = self.unixTime(d.timestamp)
                let p = d.pressure.doubleValue, alt = d.relativeAltitude.doubleValue
                self.write(ProbeFormat.pressure, "\(RecordingFormat.unix(t)),\(String(format: "%.4f", p)),\(String(format: "%.3f", alt))", at: t)
                self.latest["air.pressure kPa"] = p
                self.latest["air.relative altitude m"] = alt
            }
        } else {
            note("Barometer: not available")
        }
        // no absolute altitude: it keeps the GPS running
    }

    private func startPedometer(since: Date) {
        guard CMPedometer.isStepCountingAvailable() else { note("Pedometer: not available"); return }
        pedometer.startUpdates(from: since) { [weak self] data, error in
            guard let self else { return }
            if let error { self.note("Pedometer: \(error.localizedDescription)"); return }
            guard let d = data else { return }
            let t = d.endDate.timeIntervalSince1970
            let distance = d.distance?.doubleValue
            let up = d.floorsAscended?.doubleValue
            let down = d.floorsDescended?.doubleValue
            let cadence = d.currentCadence?.doubleValue
            let pace = d.currentPace?.doubleValue
            let avgPace = d.averageActivePace?.doubleValue
            let steps = d.numberOfSteps.intValue
            let line = "\(RecordingFormat.unix(t)),\(steps),\(Self.opt(distance)),\(Self.opt(up, "%.0f")),\(Self.opt(down, "%.0f")),\(Self.opt(cadence)),\(Self.opt(pace)),\(Self.opt(avgPace))"
            self.queue.async {
                self.write(ProbeFormat.steps, line, at: t)
                self.latest["steps.since start"] = Double(steps)
                if let distance { self.latest["steps.distance m"] = distance }
                if let up { self.latest["steps.floors up"] = up }
                if let down { self.latest["steps.floors down"] = down }
                if let cadence { self.latest["steps.cadence /s"] = cadence }
                if let pace { self.latest["steps.pace s/m"] = pace }
            }
        }
        if CMPedometer.isPedometerEventTrackingAvailable() {
            pedometer.startEventUpdates { [weak self] event, _ in
                guard let self, let e = event else { return }
                let t = e.date.timeIntervalSince1970
                let kind = e.type == .pause ? "pause" : "resume"
                self.queue.async {
                    self.write(ProbeFormat.stepEvents, "\(RecordingFormat.unix(t)),\(kind)", at: t)
                    self.latest["steps.last event"] = kind
                }
            }
        }
    }

    /// today's totals from the pedometer's history (every minute, with the status)
    private func queryPedometerToday() {
        guard CMPedometer.isStepCountingAvailable() else { return }
        let start = Calendar.current.startOfDay(for: Date())
        pedometer.queryPedometerData(from: start, to: Date()) { [weak self] data, _ in
            guard let self, let d = data else { return }
            let steps = d.numberOfSteps.doubleValue
            let distance = d.distance?.doubleValue
            let floors = d.floorsAscended?.doubleValue
            self.queue.async {
                self.latest["steps.today"] = steps
                if let distance { self.latest["steps.today distance m"] = distance }
                if let floors { self.latest["steps.today floors up"] = floors }
            }
        }
    }

    private func startActivity() {
        guard CMMotionActivityManager.isActivityAvailable() else { note("Motion activity: not available"); return }
        activityManager.startActivityUpdates(to: opQueue) { [weak self] a in
            guard let self, let a else { return }
            let t = a.startDate.timeIntervalSince1970
            let flags: [Bool] = [a.stationary, a.walking, a.running, a.cycling, a.automotive, a.unknown]
            let line = "\(RecordingFormat.unix(t)),\(flags.map { $0 ? "1" : "0" }.joined(separator: ",")),\(a.confidence.rawValue)"
            self.write(ProbeFormat.activity, line, at: Date().timeIntervalSince1970)
            self.gestures.walking = a.walking || a.running
            self.latest["activity.now"] = Self.activityName(a)
            self.latest["activity.confidence"] = Double(a.confidence.rawValue)
            let moves = a.walking || a.running || a.cycling || a.automotive
            DispatchQueue.main.async {
                guard moves != self.moving else { return }
                self.moving = moves
                if moves { self.requestFixIfDue() }         // set off: the next fix comes sooner
            }
        }
    }

    /// one label for an activity update, which can set several flags at once (stationary in a car)
    private static func activityName(_ a: CMMotionActivity) -> String {
        if a.automotive { return "automotive" }
        if a.cycling { return "cycling" }
        if a.running { return "running" }
        if a.walking { return "walking" }
        if a.stationary { return "stationary" }
        return "unknown"
    }

    // MARK: location (main thread)

    /// one fix this often (s): while you walk, ride or drive, and while you stay. Enough for the places (10 minutes
    /// within 150 m). Continuous best-accuracy updates kept the GPS on all day, or the iPhone's, which the watch
    /// borrows while it is near.
    static let locationEvery = (moving: 60.0, still: 180.0)

    private func startLocation() {
        let m = location ?? CLLocationManager()
        m.delegate = self
        m.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        m.distanceFilter = kCLDistanceFilterNone
        m.activityType = .other
        if let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String], modes.contains("location") {
            m.allowsBackgroundLocationUpdates = true
        }
        location = m
        if m.authorizationStatus == .notDetermined { m.requestWhenInUseAuthorization() }
        lastFixRequest = .distantPast
        locationTimer?.invalidate()
        locationTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.requestFixIfDue() }
        requestFixIfDue()
    }

    private func requestFixIfDue() {
        guard running, !asleep, let m = location else { return }
        let every = moving ? Self.locationEvery.moving : Self.locationEvery.still
        guard Date().timeIntervalSince(lastFixRequest) >= every - 1 else { return }
        lastFixRequest = Date()
        m.requestLocation()
    }

    private func stopLocation() {
        locationTimer?.invalidate()
        locationTimer = nil
        location?.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for l in locations {
            let t = l.timestamp.timeIntervalSince1970
            var parts: [String] = [RecordingFormat.unix(t)]
            parts.append(String(format: "%.7f", l.coordinate.latitude))
            parts.append(String(format: "%.7f", l.coordinate.longitude))
            parts.append(String(format: "%.2f", l.altitude))
            parts.append(String(format: "%.2f", l.ellipsoidalAltitude))
            parts.append(String(format: "%.1f", l.horizontalAccuracy))
            parts.append(String(format: "%.1f", l.verticalAccuracy))
            parts.append(String(format: "%.2f", l.speed))
            parts.append(String(format: "%.2f", l.speedAccuracy))
            parts.append(String(format: "%.1f", l.course))
            parts.append(String(format: "%.1f", l.courseAccuracy))
            parts.append(l.floor.map { String($0.level) } ?? "")
            let line = parts.joined(separator: ",")
            let lat = l.coordinate.latitude, lon = l.coordinate.longitude
            let acc = l.horizontalAccuracy, alt = l.altitude, speed = l.speed
            PlaceWatch.shared.fix(t: t, lat: lat, lon: lon, accuracy: acc, speed: speed)
            queue.async {
                self.write(ProbeFormat.location, line, at: t)
                self.latest["gps.latitude"] = lat
                self.latest["gps.longitude"] = lon
                self.latest["gps.accuracy m"] = acc
                self.latest["gps.altitude m"] = alt
                self.latest["gps.speed m/s"] = speed
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let h = newHeading
        let t = h.timestamp.timeIntervalSince1970
        let line = "\(RecordingFormat.unix(t)),\(String(format: "%.1f", h.magneticHeading)),\(String(format: "%.1f", h.trueHeading)),\(String(format: "%.1f", h.headingAccuracy)),\(String(format: "%.2f", h.x)),\(String(format: "%.2f", h.y)),\(String(format: "%.2f", h.z))"
        let magnetic = h.magneticHeading, accuracy = h.headingAccuracy
        queue.async {
            self.write(ProbeFormat.compass, line, at: t)
            self.latest["gps.compass deg"] = magnetic
            self.latest["gps.compass accuracy deg"] = accuracy
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        if s == .denied || s == .restricted { note("Location: not allowed for Sage") }
        if running && (s == .authorizedWhenInUse || s == .authorizedAlways) {
            lastFixRequest = .distantPast
            requestFixIfDue()
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        note("Location: \(error.localizedDescription)")
    }

    // MARK: Health

    /// what an Apple Watch SE 3 records itself (no blood oxygen, ECG/AFib, depth or water temperature; walking
    /// steadiness, gait and stair speed come from the iPhone; cycling power/cadence need external sensors)
    static let quantityIDs: [HKQuantityTypeIdentifier] = [
        .heartRate, .restingHeartRate, .walkingHeartRateAverage, .heartRateVariabilitySDNN, .heartRateRecoveryOneMinute,
        .respiratoryRate, .appleSleepingWristTemperature, .vo2Max,
        .stepCount, .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .swimmingStrokeCount, .flightsClimbed,
        .activeEnergyBurned, .basalEnergyBurned, .appleExerciseTime, .appleStandTime, .appleMoveTime,
        .environmentalAudioExposure, .headphoneAudioExposure, .timeInDaylight, .physicalEffort,
        .runningSpeed, .runningPower, .runningStrideLength, .runningVerticalOscillation, .runningGroundContactTime,
        .numberOfTimesFallen
    ]

    static let categoryIDs: [HKCategoryTypeIdentifier] = [
        .sleepAnalysis, .appleStandHour, .highHeartRateEvent, .lowHeartRateEvent, .irregularHeartRhythmEvent,
        .mindfulSession, .environmentalAudioExposureEvent, .headphoneAudioExposureEvent, .handwashingEvent,
        .lowCardioFitnessEvent
    ]

    private static var quantityTypes: [HKQuantityType] {
        quantityIDs.compactMap { HKObjectType.quantityType(forIdentifier: $0) }
    }

    private static var sampleTypes: [HKSampleType] {
        var types: [HKSampleType] = quantityTypes
        for id in categoryIDs {
            if let t = HKObjectType.categoryType(forIdentifier: id) { types.append(t) }
        }
        types.append(HKSeriesType.heartbeat())
        types.append(HKObjectType.workoutType())
        return types
    }

    /// units to try when Health gives no preferred unit for a type
    private static let fallbackUnits: [HKUnit] = {
        let perMinute: HKUnit = HKUnit.count().unitDivided(by: HKUnit.minute())
        let vo2: HKUnit = HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: HKUnit.minute()))
        let effort: HKUnit = HKUnit.kilocalorie().unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: HKUnit.hour()))
        let speed: HKUnit = HKUnit.meter().unitDivided(by: HKUnit.second())
        let units: [HKUnit] = [perMinute, HKUnit.count(), HKUnit.meter(), HKUnit.kilocalorie(), HKUnit.percent(),
                               HKUnit.degreeCelsius(), HKUnit.secondUnit(with: .milli), HKUnit.minute(),
                               HKUnit.decibelAWeightedSoundPressureLevel(), vo2, effort, speed, HKUnit.gramUnit(with: .kilo),
                               HKUnit.watt(), HKUnit.siemen()]
        return units
    }()

    private static var shareTypes: Set<HKSampleType> {
        var s: Set<HKSampleType> = [HKObjectType.workoutType()]
        if let t = HKObjectType.quantityType(forIdentifier: .heartRate) { s.insert(t) }
        if let t = HKObjectType.quantityType(forIdentifier: .activeEnergyBurned) { s.insert(t) }
        if let t = HKObjectType.quantityType(forIdentifier: .basalEnergyBurned) { s.insert(t) }
        return s
    }

    private func startHealth(since: Date, recovered: HKWorkoutSession?) {
        guard HKHealthStore.isHealthDataAvailable() else {
            note("Health: not available, so no workout session: the probe only runs while the app is in front")
            return
        }
        let read: Set<HKObjectType> = Set(Self.sampleTypes.map { $0 as HKObjectType })
        store.requestAuthorization(toShare: Self.shareTypes, read: read) { [weak self] _, error in
            guard let self else { return }
            if let error { self.note("Health access: \(error.localizedDescription)") }
            DispatchQueue.main.async {
                guard self.running else { return }
                if self.store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingDenied {
                    self.note("Health: workouts are off for Sage (iPhone: Settings › Health › Data Access & Devices › Sage), so no workout session and no live heart rate")
                }
                self.healthReady = true
                if let s = recovered { self.adopt(s, start: since) } else { self.beginSession(start: since) }
            }
            let quantities: Set<HKQuantityType> = Set(Self.quantityTypes)
            self.store.preferredUnits(for: quantities) { map, _ in
                self.queue.async { self.units = map }
                DispatchQueue.main.async { self.runHealthQueries(since: since) }
            }
        }
    }

    // MARK: workout session (main thread)

    /// Health access was answered: from now on the watchdog may (re)start the session
    private var healthReady = false

    /// like a workout app: the session must never end. Called every 5 s; starts a new one if it ended or failed.
    private func keepSessionAlive() {
        guard running, healthReady, session == nil else { return }
        beginSession(start: Date())
    }

    private func beginSession(start: Date) {
        guard session == nil else { return }
        let config = WatchLaunch.configuration()
        do {
            let s = try HKWorkoutSession(healthStore: store, configuration: config)
            let b = s.associatedWorkoutBuilder()
            b.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
            s.delegate = self
            b.delegate = self
            session = s
            builder = b
            s.startActivity(with: start)
            b.beginCollection(withStart: start) { [weak self] _, error in
                if let error { self?.note("Workout: \(error.localizedDescription)") }
            }
            sessionRunning = true
            event("session_start", "")
        } catch {
            note("Workout session: \(error.localizedDescription)")
            event("session_error", error.localizedDescription)
        }
    }

    private func adopt(_ s: HKWorkoutSession, start: Date) {
        let b = s.associatedWorkoutBuilder()
        b.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: s.workoutConfiguration)
        s.delegate = self
        b.delegate = self
        session = s
        builder = b
        sessionRunning = true
        event("session_recovered", "")
    }

    private func endSession() {
        guard let s = session else { return }
        s.end()
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                        from fromState: HKWorkoutSessionState, date: Date) {
        if toState == .paused {
            workoutSession.resume()         // never paused: the probe keeps recording
            return
        }
        guard toState == .ended else { return }
        event("session_end", "the watchdog starts a new one")
        let b = builder
        DispatchQueue.main.async {
            self.session = nil
            self.builder = nil
            self.sessionRunning = false
        }
        // nothing goes to Health: the session only keeps the probe alive
        b?.endCollection(withEnd: date) { _, _ in b?.discardWorkout() }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        note("Workout session: \(error.localizedDescription)")
        event("session_fail", error.localizedDescription)
        // drop it; the watchdog starts a new one within 5 s
        DispatchQueue.main.async {
            guard self.session === workoutSession else { return }
            workoutSession.end()
            self.session = nil
            self.builder = nil
            self.sessionRunning = false
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    /// the live workout's newest values (heart rate about every 5 s, energy), straight into the snapshot
    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        var values: [(String, Double, String)] = []
        for type in collectedTypes {
            guard let q = type as? HKQuantityType, let stats = workoutBuilder.statistics(for: q) else { continue }
            let name = ProbeFormat.shortType(q.identifier)
            if let recent = stats.mostRecentQuantity() {
                for u in Self.fallbackUnits where recent.is(compatibleWith: u) {
                    values.append((name, recent.doubleValue(for: u), u.unitString))
                    break
                }
            }
            if let sum = stats.sumQuantity() {
                for u in Self.fallbackUnits where sum.is(compatibleWith: u) {
                    values.append((name + " total", sum.doubleValue(for: u), u.unitString))
                    break
                }
            }
        }
        queue.async {
            for (name, v, unit) in values {
                self.latest["workout.\(name)"] = v
                if name == "HeartRate" {
                    self.seen["heart"] = Date().timeIntervalSince1970
                    WakeAlarm.shared.heartRate(t: Date().timeIntervalSince1970, bpm: v)
                }
                self.latest["unit.workout.\(name)"] = unit
            }
        }
    }

    /// one anchored query per type: everything from 24 h before the start, then every new sample (main thread)
    private func runHealthQueries(since: Date) {
        guard running else { return }
        let predicate = HKQuery.predicateForSamples(withStart: healthFrom, end: nil, options: [])
        for type in Self.sampleTypes {
            let handler: (HKAnchoredObjectQuery, [HKSample]?, [HKDeletedObject]?, HKQueryAnchor?, Error?) -> Void = { [weak self] _, samples, _, _, _ in
                guard let self, let samples, !samples.isEmpty else { return }
                self.queue.async { self.logHealth(samples) }
            }
            let q = HKAnchoredObjectQuery(type: type, predicate: predicate, anchor: nil, limit: HKObjectQueryNoLimit, resultsHandler: handler)
            q.updateHandler = handler
            healthQueries.append(q)
            store.execute(q)
        }
    }

    /// runs on queue
    private func logHealth(_ samples: [HKSample]) {
        let now = Date().timeIntervalSince1970
        let sorted = samples.sorted { $0.startDate < $1.startDate }
        for s in sorted {
            var value = ""
            var unit = ""
            var number: Double?
            var name = ProbeFormat.shortType(s.sampleType.identifier)
            if let q = s as? HKQuantitySample {
                if let u = unitFor(q) {
                    let v: Double = q.quantity.doubleValue(for: u)
                    number = v
                    value = String(format: "%.4f", v)
                    unit = u.unitString
                } else {
                    value = ProbeFormat.field(q.quantity.description)
                }
            } else if let c = s as? HKCategorySample {
                number = Double(c.value)
                value = String(c.value)
                unit = "category"
            } else if let series = s as? HKHeartbeatSeriesSample {
                number = Double(series.count)
                value = String(series.count)
                unit = "beats"
                name = "HeartbeatSeries"
                if seenSeries.insert(series.uuid).inserted {
                    DispatchQueue.main.async { self.readBeats(series) }
                }
            } else if let w = s as? HKWorkout {
                number = w.duration
                value = String(format: "%.0f", w.duration)
                unit = "s"
                name = "Workout\(w.workoutActivityType.rawValue)"
            }
            let source = ProbeFormat.field(s.sourceRevision.source.name)
            let device = ProbeFormat.field(s.device?.model ?? "")
            let line = "\(RecordingFormat.unix(s.startDate)),\(RecordingFormat.unix(s.endDate)),\(name),\(value),\(ProbeFormat.field(unit)),\(source),\(device)"
            // rotation by the moment of writing: 24 h of backfill must not open a chunk per old sample
            write(ProbeFormat.health, line, at: now)
            if let number {
                latest["hk.\(name)"] = number
                seen["hk.\(name)"] = now
                latest["unit.hk.\(name)"] = unit
            }
        }
    }

    /// runs on queue
    private func unitFor(_ q: HKQuantitySample) -> HKUnit? {
        if let u = units[q.quantityType], q.quantity.is(compatibleWith: u) { return u }
        for u in Self.fallbackUnits where q.quantity.is(compatibleWith: u) { return u }
        return nil
    }

    /// every beat of one heartbeat series (main thread: starts the query)
    private func readBeats(_ series: HKHeartbeatSeriesSample) {
        let start = series.startDate.timeIntervalSince1970
        let q = HKHeartbeatSeriesQuery(heartbeatSeries: series) { [weak self] _, offset, gap, _, error in
            guard let self, error == nil else { return }
            let t = start + offset
            let line = "\(RecordingFormat.unix(t)),\(RecordingFormat.unix(start)),\(String(format: "%.4f", offset)),\(gap ? 1 : 0)"
            self.queue.async { self.write(ProbeFormat.beats, line, at: Date().timeIntervalSince1970) }
        }
        store.execute(q)
    }

    // MARK: status and snapshots

    private func startTimers() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.logStatus() }
        logStatus()
        queryPedometerToday()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.sendSnapshot() }
        timer.resume()
        snapshotTimer?.cancel()
        snapshotTimer = timer
    }

    /// main thread, every 5 s: the workout session's watchdog; every 30 s: the watch itself
    private var statusTicks = 0
    private func logStatus() {
        statusTicks += 1
        keepSessionAlive()
        // how far the recording surely reaches: a later start fills everything after this from the system's logs
        let motionSeen = max(lastSeen[ProbeFormat.motion] ?? 0, lastSeen[ProbeFormat.accel] ?? 0)
        if motionSeen > 0 { UserDefaults.standard.set(motionSeen, forKey: Saved.covered) }
        if statusTicks % 720 == 0 { startSensorRecorder() }       // hourly: the system log never runs out
        if statusTicks % 12 == 0 { queryPedometerToday() }
        guard statusTicks % 6 == 1 else { return }
        let device = WKInterfaceDevice.current()
        device.isBatteryMonitoringEnabled = true
        let battery = Double(device.batteryLevel)
        let batteryState: String
        switch device.batteryState {
        case .charging: batteryState = "charging"
        case .full: batteryState = "full"
        case .unplugged: batteryState = "unplugged"
        default: batteryState = "unknown"
        }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let waterLock = device.isWaterLockEnabled
        let wrist = device.wristLocation == .left ? "left" : "right"
        let crown = device.crownOrientation == .left ? "left" : "right"
        let appState: String
        switch WKApplication.shared().applicationState {
        case .active: appState = "active"
        case .inactive: appState = "inactive"
        case .background: appState = "background"
        @unknown default: appState = "unknown"
        }
        let reachable = WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable
        let uptime = ProcessInfo.processInfo.systemUptime
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        let freeBytes = (attrs?[.systemFreeSize] as? NSNumber)?.doubleValue ?? -1
        let freeMB = freeBytes >= 0 ? freeBytes / 1_048_576 : -1
        let recorder = sessionRunning
        let pending = Outbox.shared.pending
        let t = Date().timeIntervalSince1970
        let offset = t - uptime
        queue.async {
            self.bootOffset = offset
            var parts: [String] = [RecordingFormat.unix(t), String(format: "%.2f", battery), batteryState, thermal]
            parts.append(lowPower ? "1" : "0")
            parts.append(waterLock ? "1" : "0")
            parts.append(wrist)
            parts.append(crown)
            parts.append(appState)
            parts.append(reachable ? "1" : "0")
            parts.append(String(format: "%.0f", uptime))
            parts.append(String(format: "%.0f", freeMB))
            parts.append(recorder ? "1" : "0")
            parts.append(String(pending))
            parts.append(String(self.lineCount))
            self.write(ProbeFormat.device, parts.joined(separator: ","), at: t)
            self.latest["watch.battery %"] = battery * 100
            self.latest["watch.battery state"] = batteryState
            self.latest["watch.thermal"] = thermal
            self.latest["watch.low power"] = lowPower ? "on" : "off"
            self.latest["watch.water lock"] = waterLock ? "on" : "off"
            self.latest["watch.wrist"] = "\(wrist), crown \(crown)"
            self.latest["watch.app state"] = appState
            self.latest["watch.free MB"] = freeMB
            self.latest["watch.uptime h"] = uptime / 3600
            self.latest["watch.workout session"] = recorder ? "running" : "off"
            self.latest["watch.files waiting"] = Double(pending)
        }
    }

    /// runs on queue, once a second
    private func sendSnapshot() {
        // buffered lines reach the file every 5 s: a crash loses at most those (events are written at once)
        snapshotTicks += 1
        if snapshotTicks % 5 == 0 { for f in files.values { f.flush() } }
        let now = Date().timeIntervalSince1970
        let live = now < liveUntil
        var snap: [String: Any] = live ? latest : [:]
        snap["t"] = now
        snap["probe.lines total"] = Double(lineCount)
        for (stream, n) in counts { snap["lines.\(ProbeFormat.title(of: stream))"] = Double(n) }
        let waveData = ProbeLink.packWave(Array(wave.suffix(50)))
        let gestureCodes = recentGestures
        let total = lineCount
        let perStream = counts
        let seenNow = seen
        DispatchQueue.main.async {
            self.totalLines = total
            self.streamLines = perStream
            self.lastSeen = seenNow
            // only while the iPhone app is open: each message wakes both radios and the iPhone app
            guard live, WCSession.isSupported() else { return }
            let s = WCSession.default
            guard s.activationState == .activated, s.isReachable else { return }
            s.sendMessage([ProbeLink.snapshotKey: snap, ProbeLink.waveKey: waveData, ProbeLink.gesturesKey: gestureCodes],
                          replyHandler: nil, errorHandler: nil)
            self.sentSnapshots += 1
        }
    }

    /// the segment's description: when, which watch, and which sensors it has (main thread)
    private func writeMeta(segment id: String, start: Date, end: Date?) {
        let device = WKInterfaceDevice.current()
        // built step by step: Xcode 26's type checker times out on large mixed literals
        var sensors: [String: Bool] = [:]
        sensors["accelerometer"] = motion.isAccelerometerAvailable
        sensors["gyroscope"] = motion.isGyroAvailable
        sensors["device_motion"] = motion.isDeviceMotionAvailable
        sensors["magnetic_reference"] = CMMotionManager.availableAttitudeReferenceFrames().contains(.xMagneticNorthZVertical)
        sensors["barometer"] = CMAltimeter.isRelativeAltitudeAvailable()
        sensors["absolute_altitude"] = CMAltimeter.isAbsoluteAltitudeAvailable()
        sensors["steps"] = CMPedometer.isStepCountingAvailable()
        sensors["distance"] = CMPedometer.isDistanceAvailable()
        sensors["floors"] = CMPedometer.isFloorCountingAvailable()
        sensors["cadence"] = CMPedometer.isCadenceAvailable()
        sensors["pace"] = CMPedometer.isPaceAvailable()
        sensors["pedometer_events"] = CMPedometer.isPedometerEventTrackingAvailable()
        sensors["activity"] = CMMotionActivityManager.isActivityAvailable()
        sensors["compass"] = CLLocationManager.headingAvailable()
        sensors["health"] = HKHealthStore.isHealthDataAvailable()
        let width = Int(device.screenBounds.width), height = Int(device.screenBounds.height)
        var meta: [String: Any] = [:]
        meta["segment"] = id
        meta["probe"] = true
        meta["start"] = start.timeIntervalSince1970
        meta["watch"] = device.model
        meta["watch_name"] = device.name
        meta["watchos"] = device.systemVersion
        meta["screen"] = "\(width)x\(height) @\(device.screenScale)x"
        meta["water_resistance_raw"] = device.waterResistanceRating.rawValue
        meta["app"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        meta["build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        meta["time_zone"] = TimeZone.current.identifier
        meta["sensors"] = sensors
        if let end {
            meta["end"] = end.timeIntervalSince1970
            meta["notes"] = notes
        }
        guard let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) else { return }
        Outbox.shared.shipData(data, name: RecordingFormat.metaName, segment: id)
    }
}

/// the sensor recorder's results as a Swift sequence (`for case let d as CMRecordedAccelerometerData in list`)
extension CMSensorDataList: Sequence {
    public func makeIterator() -> NSFastEnumerationIterator {
        NSFastEnumerationIterator(self)
    }
}
