#if FLOW_METER
import Foundation

/// Only in the test build: counts what the app itself costs. Everything stays on the watch.
final class FlowMeter: @unchecked Sendable {
    static let shared = FlowMeter()

    /// running totals since the start of the app
    struct Reading: Codable, Equatable {
        var clock = 0.0             // seconds
        var processor = 0.0         // seconds, all threads
        var energy = 0.0            // joules, as counted by the chip for this app; 0 if the chip does not say
        var wakeups = 0.0
        var frames = 0.0
        var light = 0.0             // seconds of drawing time
        var picture = 0.0
        var memory = 0.0            // MB

        static func - (a: Reading, b: Reading) -> Reading {
            Reading(clock: a.clock - b.clock, processor: a.processor - b.processor, energy: a.energy - b.energy, wakeups: a.wakeups - b.wakeups,
                    frames: a.frames - b.frames, light: a.light - b.light, picture: a.picture - b.picture, memory: a.memory)
        }

        static func + (a: Reading, b: Reading) -> Reading {
            Reading(clock: a.clock + b.clock, processor: a.processor + b.processor, energy: a.energy + b.energy, wakeups: a.wakeups + b.wakeups,
                    frames: a.frames + b.frames, light: a.light + b.light, picture: a.picture + b.picture, memory: max(a.memory, b.memory))
        }
    }

    /// the light stands still, everything else goes on
    var frozen = false
    /// no workout session, for the comparison with Apple's face
    var withoutWorkout = false

    private let lock = NSLock()
    private var frames = 0.0, light = 0.0, picture = 0.0

    /// processor seconds of this thread
    static var thread: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    func frame(light: Double, picture: Double) {
        lock.lock()
        frames += 1
        self.light += light
        self.picture += picture
        lock.unlock()
    }

    func read() -> Reading {
        var r = Reading()
        r.clock = ProcessInfo.processInfo.systemUptime
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let tick = Double(base.numer) / Double(base.denom) / 1e9

        var power = task_power_info_v2_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<task_power_info_v2_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &power) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &size) }
        }
        if ok == KERN_SUCCESS {
            r.wakeups = Double(power.cpu_energy.task_interrupt_wakeups)
            r.energy = Double(power.task_energy) / 1e9
        }
        // finished threads and running ones
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        r.processor = seconds(usage.ru_utime) + seconds(usage.ru_stime)
        if r.processor == 0 { r.processor = Double(power.cpu_energy.total_user + power.cpu_energy.total_system) * tick }

        var memory = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &memory) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        r.memory = Double(memory.phys_footprint) / 1_048_576
        lock.lock()
        r.frames = frames
        r.light = light
        r.picture = picture
        lock.unlock()
        return r
    }
}
#endif
