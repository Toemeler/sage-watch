import Foundation

/// Data lab (test build): the watch's data probe records every sensor and Health type the watch offers, ships the
/// files to the iPhone like the recorder's (10-minute chunks), and streams a snapshot of the newest values once a
/// second while the iPhone app is open (`live`).
enum ProbeLink {
    /// iPhone → watch (sendMessage with reply): [commandKey: start / stop / ship / status]
    static let commandKey = "probe"
    static let start = "start", stop = "stop", ship = "ship", status = "status"
    /// iPhone → watch, every `livePing` seconds while the iPhone app is in front: send snapshots for `liveFor` seconds.
    /// Without it the watch sends none, so neither radio nor the iPhone app wakes every second.
    static let live = "live"
    static let livePing: Double = 10
    static let liveFor: Double = 25
    /// "missed:<GestureKind>": you made that gesture and nothing fired (the watch keeps the last 12 s of motion)
    static let missedPrefix = "missed:"
    /// watch → iPhone, once a second while `live`: [snapshotKey: [String: Double or String], waveKey: Float32 |a| at 50 Hz]
    static let snapshotKey = "probeSnapshot"
    static let waveKey = "probeWave"
    /// watch → iPhone: the newest detected gestures, [GestureHit.code] (sent at once, and again with every snapshot)
    static let gesturesKey = "probeGestures"
    /// in the reply to a command: is the probe running, since when (unix seconds)
    static let runningKey = "probeRunning"
    static let sinceKey = "probeSince"

    static func packWave(_ values: [Float]) -> Data {
        values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func unpackWave(_ data: Data) -> [Float] {
        let n = data.count / MemoryLayout<Float>.size
        guard n > 0 else { return [] }
        var f = [Float](repeating: 0, count: n)
        _ = f.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return f
    }
}

/// The probe's streams. Same rules as RecordingFormat: unix time first, chunks "<stream>_<yyyyMMdd-HHmmss>.csv",
/// stream names without an underscore. The segment is "probe-<yyyyMMdd-HHmmss>".
enum ProbeFormat {
    static let segmentPrefix = "probe-"
    /// 10 minutes: every chunk is one file transfer per stream, and every transfer wakes the iPhone app
    static let chunkSeconds: Double = 600

    /// 50 Hz device motion: user acceleration (g), gravity (g), rotation rate (rad/s), attitude quaternion,
    /// roll/pitch/yaw (rad), compass heading (deg, -1: no longer recorded), magnetic field (µT, no longer recorded) and its accuracy
    static let motion = "probe-motion"
    static let motionHeader = "unix_time,ax,ay,az,gx,gy,gz,rx,ry,rz,qw,qx,qy,qz,roll,pitch,yaw,heading_deg,mx,my,mz,mag_accuracy"
    /// barometer: pressure (kPa), altitude change since the probe started (m)
    static let pressure = "probe-baro"
    static let pressureHeader = "unix_time,pressure_kpa,relative_altitude_m"
    /// absolute altitude (GPS + barometer); no longer recorded (it kept the GPS on), kept for older runs
    static let altitude = "probe-altitude"
    static let altitudeHeader = "unix_time,altitude_m,accuracy_m,precision_m"
    /// Apple's step counter since the probe started (cumulative)
    static let steps = "probe-steps"
    static let stepsHeader = "unix_time,steps,distance_m,floors_up,floors_down,cadence_sps,pace_spm,avg_pace_spm"
    /// pedometer pause / resume
    static let stepEvents = "probe-stepevents"
    static let stepEventsHeader = "unix_time,event"
    /// every motion-activity update with all flags (1/0) and confidence (0 low, 1 medium, 2 high)
    static let activity = "probe-activity"
    static let activityHeader = "unix_time,stationary,walking,running,cycling,automotive,unknown,confidence"
    /// every location fix
    static let location = "probe-location"
    static let locationHeader = "unix_time,lat,lon,alt_m,ellipsoidal_alt_m,h_acc_m,v_acc_m,speed_mps,speed_acc,course_deg,course_acc,floor"
    /// compass from Core Location; no longer recorded, kept for older runs
    static let compass = "probe-compass"
    static let compassHeader = "unix_time,magnetic_deg,true_deg,accuracy_deg,x,y,z"
    /// every Health sample the watch holds (24 h back, then live): quantities, categories, heartbeat series, workouts
    static let health = "probe-health"
    static let healthHeader = "unix_start,unix_end,type,value,unit,source,device"
    /// beat-to-beat times from heartbeat series (the HRV readings)
    static let beats = "probe-beats"
    static let beatsHeader = "unix_time,series_start,offset_s,preceded_by_gap"
    /// every 30 s: the watch itself
    static let device = "probe-device"
    static let deviceHeader = "unix_time,battery,battery_state,thermal,low_power,water_lock,wrist,crown,app_state,reachable,uptime_s,free_mb,workout_session,files_waiting,lines_total"
    /// the system's background accelerometer log (50 Hz, g), written for the time the app was not running
    static let gapAccel = "probe-accelgap"
    static let gapAccelHeader = "unix_time,x,y,z"
    /// asleep (night mode): the accelerometer alone at 50 Hz, total acceleration (g), instead of device motion
    static let accel = "probe-accel"
    static let accelHeader = "unix_time,x,y,z"
    /// launches, recoveries, workout session starts/ends/failures, gaps and how they were filled
    static let events = "probe-events"
    static let eventsHeader = "unix_time,event,detail"
    /// gesture lab: 100 Hz motion around every detection (4 s) and every "missed" (12 s), in the detector's frame
    static let gesture = "probe-gesture"
    static let gestureHeader = "unix_time,label,ax,ay,az,gx,gy,gz,rx,ry,rz"

    static let all: [String] = [events, health, beats, motion, accel, gapAccel, pressure, altitude, steps, stepEvents,
                                activity, location, compass, device, gesture]

    static func header(of stream: String) -> String {
        switch stream {
        case motion: return motionHeader
        case pressure: return pressureHeader
        case altitude: return altitudeHeader
        case steps: return stepsHeader
        case stepEvents: return stepEventsHeader
        case activity: return activityHeader
        case location: return locationHeader
        case compass: return compassHeader
        case health: return healthHeader
        case beats: return beatsHeader
        case device: return deviceHeader
        case gapAccel: return gapAccelHeader
        case accel: return accelHeader
        case events: return eventsHeader
        case gesture: return gestureHeader
        default: return "unix_time,value"
        }
    }

    static func title(of stream: String) -> String {
        switch stream {
        case motion: return "Device motion 50 Hz"
        case pressure: return "Barometer"
        case altitude: return "Absolute altitude"
        case steps: return "Pedometer"
        case stepEvents: return "Pedometer pause/resume"
        case activity: return "Motion activity"
        case location: return "Location"
        case compass: return "Compass"
        case health: return "Health samples"
        case beats: return "Heartbeat intervals"
        case device: return "Watch status"
        case gapAccel: return "Accelerometer while closed"
        case accel: return "Accelerometer 50 Hz (asleep)"
        case events: return "Events and gaps"
        case gesture: return "Gesture snippets 100 Hz"
        default: return stream
        }
    }

    /// a value that goes into one CSV field: no commas, no line breaks
    static func field(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ")
    }

    /// "HKQuantityTypeIdentifierHeartRate" -> "HeartRate"
    static func shortType(_ identifier: String) -> String {
        for p in ["HKQuantityTypeIdentifier", "HKCategoryTypeIdentifier", "HKDataTypeIdentifier", "HKWorkoutTypeIdentifier"]
        where identifier.hasPrefix(p) {
            return String(identifier.dropFirst(p.count))
        }
        return identifier
    }
}
