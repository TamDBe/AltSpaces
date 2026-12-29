import AppKit
import ApplicationServices
import os

/// Hears from WindowManager when Mission Control opens and closes on macOS 27.
///
/// It refuses to be observed for these notifications by name ("unsupported"),
/// but sends them to those who ask for all of its notifications, as VoiceOver
/// does. That isn't documented, so don't count on it: see `Trust`.
@MainActor
final class MissionControlAnnouncements {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "missioncontrol")

    enum Event: Equatable {
        case opens, closes

        /// nil for everything else WindowManager tells.
        nonisolated init?(_ notification: String) {
            switch notification {
            case "AXExposeShowAllWindows", "AXExposeShowFrontWindows", "AXExposeShowDesktop": self = .opens
            case "AXExposeExit": self = .closes
            default: return nil
            }
        }
    }

    /// Whether openings are announced, going by the last ones: only then is there
    /// no need to keep looking for Mission Control.
    struct Trust: Equatable {
        private(set) var isEarned = false
        private var openAnnounced: CFTimeInterval = -.infinity

        mutating func heard(_ event: Event, at time: CFTimeInterval) {
            guard event == .opens else { return }
            openAnnounced = time
            isEarned = true
        }

        /// Mission Control was seen from `opened` on, and is closed now. Its
        /// opening may be announced a little before we see it.
        mutating func closed(opened: CFTimeInterval) {
            if openAnnounced < opened - 2 { isEarned = false }
        }
    }

    private let observer: AXObserver
    private let handler: (Event) -> Void

    /// nil if WindowManager can't be observed (without Accessibility access, say).
    init?(of owner: NSRunningApplication, handler: @escaping (Event) -> Void) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            let name = notification as String
            guard let refcon, let event = Event(name) else { return }
            let me = Unmanaged<MissionControlAnnouncements>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                MissionControlAnnouncements.log.notice("WindowManager: \(name, privacy: .public)")
                me.handler(event)
            }
        }
        guard AXObserverCreate(owner.processIdentifier, callback, &created) == .success, let created else { return nil }
        observer = created
        self.handler = handler
        let result = AXObserverAddNotification(created, AXUIElementCreateApplication(owner.processIdentifier), "*" as CFString,
                                               Unmanaged.passUnretained(self).toOpaque())
        Self.log.notice("observe WindowManager: \(result.rawValue, privacy: .public)")
        guard result == .success else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
    }

    /// Call before letting go of it.
    func stop() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
