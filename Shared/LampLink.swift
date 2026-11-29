import Foundation

/// Watch → iPhone: switch the WiZ lamps. watchOS cannot send UDP, so the watch asks the iPhone, which talks to the
/// bulbs on the home network (local WiZ API, UDP 38899).
///
/// [commandKey: toggle, idKey: <uuid>, reasonKey: <gesture>] with reply [okKey, onKey, countKey, totalKey, errorKey].
/// The watch sends the same id again until it gets a reply; the iPhone switches once per id.
enum LampLink {
    static let commandKey = "lamp"
    static let toggle = "toggle", status = "status"
    static let idKey = "lampID"
    static let reasonKey = "lampReason"

    static let okKey = "ok"
    static let onKey = "on"
    static let countKey = "count"        // bulbs confirmed in the new state
    static let totalKey = "total"        // bulbs known
    static let errorKey = "error"
    static let msKey = "ms"              // how long the iPhone took

    /// the gestures that switch the lamp
    static let gestures: Set<GestureKind> = [.pinch2, .systemDoubleTap]
}
