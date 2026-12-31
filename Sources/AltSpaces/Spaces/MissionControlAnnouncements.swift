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
        /// Mission Control opens.
        case opens
        /// App Exposé or Show Desktop does.
        case opensOther
        case closes

        /// nil for everything else WindowManager tells.
        nonisolated init?(_ notification: String) {
            switch notification {
            case "AXExposeShowAllWindows": self = .opens
            case "AXExposeShowFrontWindows", "AXExposeShowDesktop": self = .opensOther
            case "AXExposeExit": self = .closes
            default: return nil
            }
        }
    }

    /// Whether openings of Mission Control are announced, going by the last one
    /// that was seen: only then is there no need to keep looking for it. An
    /// announcement alone proves nothing, it has to be seen open as well.
    struct Trust: Equatable {
        private(set) var isEarned = false
        /// Announced, and not closed since.
        private var announced: CFTimeInterval?
        private var isOpen = false
        private var wasAnnounced = false

        mutating func heard(_ event: Event, at time: CFTimeInterval) {
            guard event == .opens else { announced = nil; return }
            // Kept while it is open too: it may have closed and opened again
            // before we noticed.
            announced = time
            if isOpen { confirm() }
        }

        /// Mission Control was seen to be open. Mostly it is announced a little earlier.
        mutating func opened(at time: CFTimeInterval) {
            isOpen = true
            wasAnnounced = false
            if let announced, time - announced < 2 { confirm() }
        }

        mutating func closed() {
            if isOpen, !wasAnnounced { isEarned = false }
            isOpen = false
        }

        private mutating func confirm() {
            wasAnnounced = true
            isEarned = true
        }
    }

    /// Does something over and over for a while. Started again, the earlier round
    /// is over and can't end the new one.
    @MainActor
    final class Repeater {
        private var round = 0

        /// Goes on until `body` returns true or the time is up.
        func start(for duration: CFTimeInterval, _ body: @escaping () -> Bool) {
            stop()
            step(round, until: CACurrentMediaTime() + duration, body)
        }

        func stop() { round += 1 }

        private func step(_ round: Int, until end: CFTimeInterval, _ body: @escaping () -> Bool) {
            guard round == self.round, CACurrentMediaTime() < end, !body() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
                MainActor.assumeIsolated { self?.step(round, until: end, body) }
            }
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
