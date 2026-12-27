import AppKit

/// Makes Mission Control on macOS 27 expand its Spaces bar, as it does when the
/// pointer touches it, without the pointer going there.
///
/// WindowManager opens the bar for a mouse-moved event on the connection it
/// also gets the Dock's gestures on, wherever the pointer is (measured on
/// 27.3.1). An event for that connection can't be sent directly. But a gesture
/// event goes there by itself, so an empty one is sent, and turned into the
/// mouse move on its way into WindowManager. Nothing but WindowManager ever sees
/// a mouse event. (The Dock gets the empty gesture too, which does nothing.)
///
/// The bar only opens as the pointer comes in. Opened again before it has quite
/// closed (0.4 s), Mission Control still has it in the bar from the last time.
/// So every touch is two moves: out of the bar, then in. Once it is open, going
/// out doesn't close it.
@MainActor
final class SpacesBarTouch {
    /// Marks our own events among the user's gestures.
    private nonisolated static let markOut: Int64 = 0x4153_4254, markIn: Int64 = 0x4153_4255
    /// From the bar to well below it.
    private nonisolated static let wayOut: CGFloat = 400
    private nonisolated static let gesture: UInt32 = 30 // kCGSEventDockControl
    private nonisolated static let connection = CGEventField(rawValue: 85)!

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var point = CGPoint.zero

    /// `point`: in the bar, global with the origin at the top left. False if
    /// WindowManager can't be reached. Call `end` when done.
    func touch(at point: CGPoint) -> Bool {
        self.point = point
        guard listen(), let type = CGEventType(rawValue: Self.gesture) else { return false }
        for mark in [Self.markOut, Self.markIn] {
            guard let event = CGEvent(source: nil) else { return false }
            event.type = type
            event.setIntegerValueField(.eventSourceUserData, value: mark)
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }

    func end() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        (tap, source) = (nil, nil)
    }

    private func listen() -> Bool {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true) // macOS turns off a slow one
            return true
        }
        guard let process = MissionControlTree.owner?.processIdentifier, let tap = CGEvent.tapCreateForPid(
            pid: process, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: 1 << CGEventMask(Self.gesture),
            callback: { _, _, event, refcon in
                let mark = event.getIntegerValueField(.eventSourceUserData)
                if let refcon, mark == SpacesBarTouch.markOut || mark == SpacesBarTouch.markIn {
                    let me = Unmanaged<SpacesBarTouch>.fromOpaque(refcon).takeUnretainedValue()
                    var point = MainActor.assumeIsolated { me.point }
                    if mark == SpacesBarTouch.markOut { point.y += SpacesBarTouch.wayOut }
                    if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
                        move.setIntegerValueField(SpacesBarTouch.connection, value: event.getIntegerValueField(SpacesBarTouch.connection))
                        return Unmanaged.passRetained(move)
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }
}
