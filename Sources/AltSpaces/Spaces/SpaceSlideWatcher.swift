import Foundation
import QuartzCore

/// Tells where a display is headed while it slides between Spaces.
///
/// macOS only reports the new Space once the slide is over. Meanwhile the window
/// server moves every Space of the display sideways, and how far each one is
/// can be read (checked on macOS 26: 0 for all of them at rest; during a slide
/// the Space you're on moves out and its neighbor in, a screen and a gap apart).
/// The one coming in on the side the slide moves to is where it's headed. A
/// swipe that turns back is headed home again.
final class SpaceSlideWatcher: @unchecked Sendable {
    struct Display { let uuid: String; let current: SkyLight.SpaceID; let spaces: [SkyLight.SpaceID] }

    /// Called on the main thread: the Space a display is headed to, or nil once
    /// it is at rest again.
    var onChange: @MainActor (String, SkyLight.SpaceID?) -> Void = { _, _ in }

    private let lock = NSLock()
    private var displays: [Display] = []
    private var thread: Thread?

    /// The displays and their Spaces, in order, as last read.
    @MainActor func watch(_ displays: [Display]) {
        lock.withLock { self.displays = displays }
        guard thread == nil, SkyLight.canReadSpaceOffsets else { return }
        let connection = SkyLight.connection
        let thread = Thread { [weak self] in self?.run(connection) }
        thread.name = "Space slides"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
    }

    private func run(_ connection: SkyLight.ConnectionID) {
        var last: [String: [SkyLight.SpaceID: CGFloat]] = [:] // offsets, while moving
        var heading: [String: SkyLight.SpaceID] = [:]
        while true { autoreleasepool { // SkyLight autoreleases, and this thread has no pool of its own
            let displays = lock.withLock { self.displays }
            var moving = false
            for display in displays {
                // At rest every Space is at 0, and the one you're on moves first.
                guard last[display.uuid] != nil || abs(SkyLight.offset(of: display.current, connection: connection)) > 0.5 else { continue }
                let offsets = Dictionary(uniqueKeysWithValues: display.spaces.map { ($0, SkyLight.offset(of: $0, connection: connection)) })
                guard offsets.values.contains(where: { abs($0) > 0.5 }) else {
                    if last.removeValue(forKey: display.uuid) != nil, heading.removeValue(forKey: display.uuid) != nil {
                        report(display.uuid, nil)
                    }
                    continue
                }
                moving = true
                defer { last[display.uuid] = offsets }
                guard let now = offsets[display.current], let before = last[display.uuid]?[display.current] else { continue }
                let speed = now - before
                guard abs(speed) > 0.5 else { continue } // held still: keep what it was
                // Moving right, the next Space comes in from the left, and the other way round.
                // (The one at 0 has arrived; it still counts, or its neighbor would take over.)
                let ahead = offsets.filter { speed > 0 ? $0.value < 2 : $0.value > -2 }
                guard let target = (speed > 0 ? ahead.max { $0.value < $1.value } : ahead.min { $0.value < $1.value })?.key,
                      heading[display.uuid] != target else { continue }
                heading[display.uuid] = target
                report(display.uuid, target)
            }
            // Often while sliding; at rest, often enough to catch a slide in its first frames.
            usleep(moving ? 4_000 : 12_000)
        } }
    }

    private func report(_ display: String, _ space: SkyLight.SpaceID?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onChange(display, space) } }
    }
}
