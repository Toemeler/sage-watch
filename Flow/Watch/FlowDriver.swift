import CoreMotion
import SwiftUI
import WatchKit

/// Connects the engine to the screen, the wrist and the saved options.
@MainActor
final class FlowDriver: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published var look: FlowLook { didSet { if look != oldValue { engine.set(look: look) } } }

    private let engine = FlowEngine()
    private let motion = CMMotionManager()

    private enum Saved {
        static let style = "flow.style", cover = "flow.background", color = "flow.color"
    }

    init() {
        let d = UserDefaults.standard
        let style = FlowStyle(rawValue: d.integer(forKey: Saved.style)) ?? .one
        let color = FlowColor.index(of: d.string(forKey: Saved.color) ?? FlowColor.standard)
        look = FlowLook(style: style, nextStyle: style, styleBlend: 0, cover: d.bool(forKey: Saved.cover) ? 1 : 0,
                        color: color, nextColor: color, colorBlend: 0)
        engine.set(look: look)
        engine.show = { [weak self] picture in
            MainActor.assumeIsolated { self?.image = picture }
        }
    }

    func run() {
        engine.run()
        startWrist()
    }

    func pause() {
        engine.pause()
        motion.stopAccelerometerUpdates()
    }

    func still(at date: Date) {
        motion.stopAccelerometerUpdates()
        engine.still(at: date)
    }

    /// Apple stops the light while the look is being changed
    func set(editing: Bool) { engine.set(editing: editing) }

    func prepareStyles() { engine.prepareStyles(at: Date()) }

    func save() {
        let d = UserDefaults.standard
        d.set(look.style.rawValue, forKey: Saved.style)
        d.set(look.cover >= 0.5, forKey: Saved.cover)
        d.set(FlowColor.all[look.color].id, forKey: Saved.color)
    }

    private func startWrist() {
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        if WKAccessibilityIsReduceMotionEnabled() {
            engine.set(wrist: nil)
            return
        }
        // The engine fetches the newest reading when it draws. Both run 30 times a second, so nothing is lost, and the
        // watch does not have to wake up once more for every reading.
        motion.accelerometerUpdateInterval = 1.0 / 30
        motion.startAccelerometerUpdates()
        engine.set(wrist: WristReader(motion).push)
    }
}

/// only touched on the queue of the engine
private final class WristReader: @unchecked Sendable {
    private let motion: CMMotionManager
    private var wrist = FlowWrist()
    private var last: TimeInterval = 0

    init(_ motion: CMMotionManager) { self.motion = motion }

    func push() -> V2 {
        if let data = motion.accelerometerData, data.timestamp != last {
            last = data.timestamp
            wrist.add(x: data.acceleration.x, y: data.acceleration.y)
        }
        return wrist.push
    }
}
