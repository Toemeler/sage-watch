import Foundation

/// What the app itself has cost since its start, for the battery log. Reading it takes some microseconds.
enum FlowMeter {
    /// seconds; also runs while the watch sleeps
    static var clock: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    /// processor seconds of all threads
    static var processor: Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9 }

    /// MB
    static var memory: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return ok == KERN_SUCCESS ? Int((Double(info.phys_footprint) / 1_048_576).rounded()) : 0
    }
}

extension FlowLogFile {
    /// a folder that is not part of any backup: the log stays on the watch and the iPhone
    static func place(_ name: String) -> URL {
        var folder = URL.applicationSupportDirectory.appending(path: "Akku", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder.appending(path: name)
    }
}
