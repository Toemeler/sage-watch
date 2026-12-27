import Foundation

/// The crown moves the colours smoothly, but the last bit to a colour comes all at once. That bit is shown as a short glide.
struct FlowGlide: Equatable {
    /// where the crown is
    private(set) var goal: Double
    /// how far the picture is still away from it
    private var left = 0.0
    private var step = 0.0

    init(_ place: Double) { goal = place }

    /// what is shown
    var place: Double { goal + left }
    var moving: Bool { left != 0 }

    mutating func move(to place: Double) {
        let now = place - goal
        if abs(now) > max(0.06, 2 * abs(step)) { left -= now }
        step = now
        goal = place
    }

    /// once per picture, 30 a second
    mutating func tick() {
        left = abs(left) < 0.004 ? 0 : 0.65 * left
    }
}
