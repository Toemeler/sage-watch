import CoreMotion
import SwiftUI
import WatchKit

/// The newest picture. Only FlowPicture watches it, so a new picture does not rebuild the whole screen 30 times a second.
@MainActor
final class FlowScreen: ObservableObject {
    @Published fileprivate(set) var image: CGImage?
}

struct FlowPicture: View {
    @ObservedObject var screen: FlowScreen

    var body: some View {
        if let image = screen.image {
            Image(decorative: image, scale: 2)
        } else {
            Color.black
        }
    }
}

/// Connects the engine to the screen, the wrist and the saved options.
@MainActor
final class FlowDriver: ObservableObject {
    let screen = FlowScreen()
    @Published var look: FlowLook {
        didSet {
            guard look != oldValue else { return }
            engine.set(look: look)
            #if targetEnvironment(simulator)
            FlowSmooth.shared.turned(to: look.colorPosition)
            #endif
        }
    }

    /// The light mode. Without it nobody asks for the lamp, and no connection opens.
    let light = LightMode(control: LampControl(way: FlowDriver.way), away: FlowDriver.away)

    private let engine = FlowEngine()
    private let motion = CMMotionManager()
    /// how the crown moves the colours; follows it from picture to picture
    private var glide = FlowGlide(0)

    private enum Saved {
        static let color = "flow.color"
    }

    init() {
        var saved = FlowLook()
        saved.color = FlowColor.index(of: UserDefaults.standard.string(forKey: Saved.color) ?? FlowColor.standard)
        saved.nextColor = saved.color
        look = saved
        engine.set(look: saved)
        glide = FlowGlide(saved.colorPosition)
        light.show = { [engine] in engine.set(lamp: $0) }
        FlowWatchLink.shared.picked = { [light] in light.control.offer($0) }
        engine.show = { [weak self, screen] picture in
            MainActor.assumeIsolated {
                screen.image = picture
                self?.follow()
                #if targetEnvironment(simulator)
                FlowSmooth.shared.picture()
                #endif
            }
        }
        FlowLogger.shared.pictures = { [engine] in engine.pictures }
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
    func set(editing: Bool) {
        engine.set(editing: editing)
        #if targetEnvironment(simulator)
        if editing { FlowSmooth.shared.opened(at: look.colorPosition) }
        #endif
    }

    /// over the internet; if that does not get through, the iPhone
    private static var way: LampWay {
        #if targetEnvironment(simulator)
        if let how = PretendWay.asked { return PretendWay(how) }
        #endif
        return LampRoute(first: FlowSwitchWay.mine, second: FlowPhoneWay())
    }

    private static var away: Double {
        #if targetEnvironment(simulator)
        if PretendWay.away > 0 { return PretendWay.away }
        #endif
        return LightDesign.away
    }

    func openLight() {
        #if targetEnvironment(simulator)
        FlowSmooth.shared.light()
        #endif
        FlowWatchLink.shared.wake()
        light.open()
    }

    // MARK: crown

    func turn(to position: Double) {
        glide.move(to: position)
        look.colorPosition = glide.place
    }

    /// always ends on one colour
    func rest() { turn(to: glide.goal.rounded()) }

    /// the same, at once
    func settle() {
        glide = FlowGlide(glide.goal.rounded())
        look.colorPosition = glide.place
    }

    private func follow() {
        guard glide.moving else { return }
        glide.tick()
        look.colorPosition = glide.place
    }

    func save() {
        UserDefaults.standard.set(FlowColor.all[look.color].id, forKey: Saved.color)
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
