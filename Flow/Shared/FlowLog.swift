import Foundation

/// One line of the battery log: what happened, and the numbers since the line before.
/// Only battery and computing values. No heart rate, no motion, no place.
struct FlowEntry: Hashable {
    enum Event: String {
        /// the app was started
        case start
        /// it came back to the screen, it left the screen
        case front, away
        /// the screen is bright, the screen is in always-on
        case awake, still
        /// nothing changed, but some time has passed or the battery shows another value
        case tick
    }

    /// running number; a jump shows that lines are missing
    var number = 0
    /// seconds since 1970
    var time = 0
    var event = Event.tick
    /// percent; nil if the watch does not say
    var battery: Double?
    var charging = false
    /// seconds in each state since the line before
    var awake = 0.0
    var still = 0.0
    var hidden = 0.0
    /// processor seconds and drawn pictures since the line before
    var processor = 0.0
    var pictures = 0
    /// MB
    var memory = 0
    /// the workout session is running
    var workout = false
    var build = 0

    static let columns = "number,time,event,battery,charging,awake,always_on,background,processor,pictures,memory,workout,build"

    var line: String {
        func tenth(_ v: Double) -> String { String((v * 10).rounded() / 10) }
        func thousandth(_ v: Double) -> String { String((v * 1000).rounded() / 1000) }
        let values: [String] = [
            String(number), String(time), event.rawValue, battery.map(tenth) ?? "", charging ? "1" : "0",
            tenth(awake), tenth(still), tenth(hidden), thousandth(processor), String(pictures), String(memory), workout ? "1" : "0", String(build),
        ]
        return values.joined(separator: ",")
    }

    init() {}

    /// nil if anything about the line is wrong
    init?(line: String) {
        let v = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard v.count == 13 else { return nil }
        func seconds(_ s: String) -> Double? { Double(s).flatMap { $0 >= 0 && $0 < 1e8 ? $0 : nil } }
        func yes(_ s: String) -> Bool? { s == "1" ? true : s == "0" ? false : nil }
        // some watches count in 32 bits: no whole number may be larger
        guard let number = Int(v[0]), number > 0, let time = Int(v[1]), time > 1_000_000_000, time < Int(Int32.max),
              let event = Event(rawValue: v[2]), let charging = yes(v[4]), let awake = seconds(v[5]), let still = seconds(v[6]),
              let hidden = seconds(v[7]), let processor = seconds(v[8]), let pictures = Int(v[9]), pictures >= 0,
              let memory = Int(v[10]), memory >= 0, let workout = yes(v[11]), let build = Int(v[12]) else { return nil }
        if !v[3].isEmpty {
            guard let level = Double(v[3]), level >= 0, level <= 100 else { return nil }
            battery = level
        }
        self.number = number
        self.time = time
        self.event = event
        self.charging = charging
        self.awake = awake
        self.still = still
        self.hidden = hidden
        self.processor = processor
        self.pictures = pictures
        self.memory = memory
        self.workout = workout
        self.build = build
    }
}

/// The log as a text file: one line per entry, new ones at the end. Damaged lines are left out when reading.
final class FlowLogFile: @unchecked Sendable {
    static let head = "# Sage Flow, battery log 1. Numbers are since the line before: seconds, processor seconds, pictures; memory in MB\n# "
        + FlowEntry.columns + "\n"
    private static let newline = UInt8(ascii: "\n")

    let url: URL
    private let limit: Int
    private let queue = DispatchQueue(label: "flow.log", qos: .utility)
    private var handle: FileHandle?
    private var next = 1
    private var size = 0

    /// `limit`: bytes. When it is reached, the older half goes.
    init(url: URL, limit: Int) {
        self.url = url
        self.limit = limit
    }

    /// The running number is given here. Does not wait for the memory chip.
    func append(_ entry: FlowEntry) { queue.async { self.add(entry) } }

    func entries() -> [FlowEntry] { queue.sync { read() } }

    /// Adds what is new. The same entries may come again, and in any order.
    @discardableResult
    func merge(_ new: [FlowEntry]) -> [FlowEntry] {
        queue.sync {
            let all = Set(read()).union(new).sorted { ($0.time, $0.number) < ($1.time, $1.number) }
            var text = Self.text(all)
            if text.count > limit { text = Self.text(Array(all.suffix(all.count / 2))) }
            close()
            try? text.write(to: url, options: .atomic)
            return all
        }
    }

    static func text(_ entries: [FlowEntry]) -> Data { Data((head + entries.map { $0.line + "\n" }.joined()).utf8) }

    static func parse(_ data: Data) -> [FlowEntry] {
        data.split(separator: newline).compactMap { FlowEntry(line: String(decoding: $0, as: UTF8.self)) }
    }

    // MARK: on the queue

    private func read() -> [FlowEntry] { (try? Data(contentsOf: url)).map(Self.parse) ?? [] }

    private func add(_ entry: FlowEntry) {
        if handle == nil { open() }
        guard let handle else { return }
        var e = entry
        e.number = next
        let text = Data((e.line + "\n").utf8)
        do { try handle.write(contentsOf: text) } catch { return close() }
        next += 1
        size += text.count
        if size > limit { shorten() }
    }

    private func close() {
        try? handle?.close()
        handle = nil
    }

    private func open() {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(Self.head.utf8).write(to: url)
        }
        guard let h = try? FileHandle(forUpdating: url) else { return }
        do {
            let end = try h.seekToEnd()
            try h.seek(toOffset: end > 4096 ? end - 4096 : 0)
            let tail = try h.readToEnd() ?? Data()
            next = max(next, (Self.parse(tail).last?.number ?? 0) + 1)
            try h.seekToEnd()
            size = Int(end)
            // the app was ended in the middle of a line
            if let last = tail.last, last != Self.newline { try h.write(contentsOf: Data([Self.newline])) }
            handle = h
        } catch { try? h.close() }
    }

    private func shorten() {
        close()
        // if this fails, the next try comes after another `limit` bytes, not with every line
        size = 0
        guard let all = try? Data(contentsOf: url) else { return }
        let rest = all.suffix(limit / 2)
        guard let cut = rest.firstIndex(of: Self.newline) else { return }
        guard (try? (Data(Self.head.utf8) + rest[rest.index(after: cut)...]).write(to: url, options: .atomic)) != nil else { return }
        open()
    }
}

/// Decides when something is written. It has no timer of its own: it is called when the app does something anyway.
/// Main thread only.
final class FlowRecorder {
    struct Reading: Equatable {
        var battery: Double?
        var charging = false
        /// running totals since the start of the app
        var processor = 0.0
        var pictures = 0
        var memory = 0
        var workout = false
    }

    private enum State { case awake, still, away }

    /// at most this often while nothing changes
    static let pause = 290.0, hiddenPause = 595.0

    private let file: FlowLogFile
    private let build: Int
    private let clock: () -> Double
    private let date: () -> Date
    private let read: () -> Reading

    private var state = State.away
    private var started = false
    private let begun: Double
    /// up to here the time is counted, and when the last line was written
    private var mark: Double
    private var written: Double
    private var left: Double
    /// always-on, but the app counts as hidden and the screen no longer as dimmed
    private var doubt: Double?
    private var last = Reading()
    private var awake = 0.0, still = 0.0, hidden = 0.0

    /// `clock`: seconds that also run while the watch sleeps
    init(file: FlowLogFile, build: Int, clock: @escaping () -> Double, date: @escaping () -> Date = Date.init, read: @escaping () -> Reading) {
        self.file = file
        self.build = build
        self.clock = clock
        self.date = date
        self.read = read
        begun = clock()
        mark = begun
        written = begun
        left = begun
    }

    /// Something changed on the screen. With a workout session the app also counts as hidden during always-on, although it
    /// is on the screen, and the two values do not change at the same moment.
    func seen(dimmed: Bool, hidden: Bool) {
        let now = clock(), next: State
        count(now)
        doubt = nil
        if dimmed {
            next = state == .away && now - left > 2 ? .away : .still
        } else if !hidden {
            next = .awake
        } else if state == .still {
            // waking up or really gone: `check` decides
            next = .still
            doubt = now
        } else {
            next = .away
        }
        let before = state
        state = next
        if next == .away, before != .away { left = now }
        guard started else { return begin(now) }
        if next != before { write(before == .away ? .front : next == .away ? .away : next == .awake ? .awake : .still, now, read()) }
    }

    /// once a minute, with the picture of the new minute
    func minute(dimmed: Bool) {
        let now = clock()
        count(now)
        if dimmed, state == .away {
            // only what is on the screen is told about the new minute
            state = .still
            still += hidden
            hidden = 0
        }
        guard started else { return begin(now) }
        let r = read()
        if now - written >= Self.pause || r.battery != last.battery || r.charging != last.charging { write(.tick, now, r) }
    }

    /// Together with the check of the workout session, every 5 seconds. That one also runs while the app is hidden.
    func check() {
        let now = clock()
        if !started {
            count(now)
            begin(now)
        } else if let since = doubt, now - since >= 2 {
            count(now)
            doubt = nil
            state = .away
            left = now
            write(.away, now, read())
        } else if state == .away, now - written >= Self.hiddenPause {
            count(now)
            write(.tick, now, read())
        }
    }

    private func count(_ now: Double) {
        let t = max(0, now - mark)
        mark = now
        switch state {
        case .awake: awake += t
        case .still: still += t
        case .away: hidden += t
        }
    }

    /// The battery level can be unknown right after the start. The first line waits for it, because it shows what the watch
    /// used while the app was not running.
    private func begin(_ now: Double) {
        let r = read()
        guard r.battery != nil || now - begun > 60 else { return }
        started = true
        write(.start, now, r)
    }

    private func write(_ event: FlowEntry.Event, _ now: Double, _ r: Reading) {
        var e = FlowEntry()
        e.time = Int(date().timeIntervalSince1970)
        e.event = event
        e.battery = r.battery
        e.charging = r.charging
        e.awake = awake
        e.still = still
        e.hidden = hidden
        e.processor = max(0, r.processor - last.processor)
        e.pictures = max(0, r.pictures - last.pictures)
        e.memory = r.memory
        e.workout = r.workout
        e.build = build
        last = r
        (awake, still, hidden) = (0, 0, 0)
        written = now
        file.append(e)
    }
}

/// The iPhone's request to the watch: every line from this second on. Nothing else of the connection uses this name.
enum FlowLogLink { static let from = "log.from" }

/// What the log says about the battery.
struct FlowSummary: Equatable {
    struct Use: Equatable {
        var hours = 0.0
        /// percent of the battery
        var percent = 0.0
        /// how often the level went down
        var steps = 0

        static func + (a: Use, b: Use) -> Use { Use(hours: a.hours + b.hours, percent: a.percent + b.percent, steps: a.steps + b.steps) }

        /// percent per hour; nil while there is too little to say something
        var perHour: Double? { hours >= 1 && percent >= 3 ? percent / hours : nil }

        /// For awake and always-on alone. The level moves in whole steps, and each one counts for the state in which it was seen.
        /// That is right on average only, so it needs several of them.
        var estimate: Double? { hours >= 0.5 && steps >= 5 ? percent / hours : nil }
    }

    /// on the screen
    var awake = Use(), still = Use()
    /// not on the screen, but the workout session goes on
    var background = Use()
    /// the app was not running, or it was hidden without a workout session
    var without = Use()
    /// hours with charging in them; they count nowhere else
    var charged = 0.0
    var processor = 0.0
    var first: Date?
    var last: Date?

    var front: Use { awake + still }

    init(_ entries: [FlowEntry]) {
        first = entries.first.map { Date(timeIntervalSince1970: Double($0.time)) }
        last = entries.last.map { Date(timeIntervalSince1970: Double($0.time)) }
        for (a, b) in zip(entries, entries.dropFirst()) { add(a, b) }
    }

    /// the last days only, counted back from the newest entry
    init(_ entries: [FlowEntry], days: Int) {
        let from = (entries.last?.time ?? 0) - days * 86400
        self.init(entries.filter { $0.time >= from })
    }

    private mutating func add(_ a: FlowEntry, _ b: FlowEntry) {
        // lines are missing in between
        guard b.number == a.number + 1 else { return }
        let passed = Double(b.time - a.time), known = b.awake + b.still + b.hidden
        // the system can start the app unseen and let it sleep until it is opened
        let gone = b.event == .start ? passed - b.awake - b.still - (b.workout ? b.hidden : 0) : 0
        var place = \FlowSummary.without, seconds = gone
        if b.event == .start {
            // a short break says nothing: nobody knows how long the app was still on the screen
            guard gone >= 600 else { return }
        } else {
            processor += b.processor
            // the clock was set in between
            guard abs(passed - known) <= 120 else { return }
            seconds = known
            if b.hidden > max(b.awake, b.still) {
                if a.workout && b.workout { place = \FlowSummary.background }
            } else {
                place = b.awake > b.still ? \FlowSummary.awake : \FlowSummary.still
            }
        }
        guard let before = a.battery, let after = b.battery else { return }
        let used = before - after
        // Nobody saw the charger while the app was not running, but a higher level can come from nothing else.
        // On the screen the level sometimes goes up by one without a charger; that takes back an earlier step.
        if a.charging || b.charging || used < (place == \FlowSummary.without ? 0 : -1.5) {
            charged += seconds / 3600
            return
        }
        self[keyPath: place].hours += seconds / 3600
        self[keyPath: place].percent += used
        if used > 0 { self[keyPath: place].steps += 1 }
    }
}
