import AppKit
import os

/// Switches Spaces the way the user would, by posting macOS's own keyboard
/// shortcuts, so the system animates and tracks the switch properly. (Setting
/// the current Space directly through SkyLight leaves windows on the wrong
/// Space on macOS 15+.)
///
/// Prefers "Switch to Desktop N" when that shortcut is turned on in System
/// Settings › Keyboard › Shortcuts › Mission Control; otherwise steps with
/// "Move left/right a space" (Ctrl+←/→, on by default).
///
/// Those step through the Spaces of the display the pointer is on. For another
/// display it uses a swipe on older macOS or briefly moves the pointer on macOS 27.
@MainActor
enum SpaceSwitcher {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "switch")

    struct Shortcut { let keyCode: CGKeyCode; let flags: CGEventFlags }

    /// `reload` reads the Spaces again, to see where a swipe ended up.
    static func switchTo(_ target: SpaceInfo, in spaces: [SpaceInfo], reload: @escaping () -> [SpaceInfo]) {
        swiping?.cancel()
        restorePointer?()
        restorePointer = nil
        let onDisplay = spaces.filter { $0.displayUUID == target.displayUUID }
        guard let from = onDisplay.firstIndex(where: { $0.isCurrent }),
              let to = onDisplay.firstIndex(where: { $0.id == target.id }), from != to
        else { return }

        if let direct = desktopShortcut(for: target) {
            log.notice("switch to desktop \(target.index, privacy: .public) via its shortcut")
            post(direct)
            return
        }
        let delta = to - from
        let area = displayArea(target.displayUUID)
        let pointer = CGEvent(source: nil)?.location
        let remoteArea = area.flatMap { bounds in
            pointer.flatMap { bounds.contains($0) ? nil : bounds }
        }
        if let remoteArea, #unavailable(macOS 27) {
            swipe(to: target, steps: delta, at: CGPoint(x: remoteArea.midX, y: remoteArea.midY), reload: reload)
            return
        }
        let step = shortcut(id: delta < 0 ? 79 : 81, fallback: Shortcut(
            keyCode: delta < 0 ? 123 : 124, flags: [.maskControl, .maskSecondaryFn]))
        guard let step else {
            log.notice("switch: Move left/right a space shortcuts are turned off")
            NSSound.beep()
            return
        }
        log.notice("switch: \(abs(delta), privacy: .public) step(s) \(delta < 0 ? "left" : "right", privacy: .public)")
        if let remoteArea, let pointer {
            stepOnOtherDisplay(step, count: abs(delta), from: onDisplay[from].id, target: target,
                               area: remoteArea, pointer: pointer, reload: reload)
        } else {
            swiping = Task { @MainActor in
                for _ in 0..<abs(delta) {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    post(step)
                }
            }
        }
    }

    /// macOS 27 can ignore synthetic Dock swipes. Route macOS's own shortcut
    /// to the other display and give the pointer back unless the user moved it.
    private static func stepOnOtherDisplay(_ step: Shortcut, count: Int, from: SkyLight.SpaceID,
                                           target: SpaceInfo, area: CGRect, pointer: CGPoint,
                                           reload: @escaping () -> [SpaceInfo]) {
        let destination = CGPoint(x: floor(area.midX), y: floor(area.midY))
        guard CGWarpMouseCursorPosition(destination) == .success else { NSSound.beep(); return }
        restorePointer = {
            if CGEvent(source: nil)?.location == destination { CGWarpMouseCursorPosition(pointer) }
        }
        swiping = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    restorePointer?()
                    restorePointer = nil
                }
            }
            var current = from
            try? await Task.sleep(for: .milliseconds(120))
            for _ in 0..<count {
                guard !Task.isCancelled, CGEvent(source: nil)?.location == destination else { return }
                post(step)
                let previous = current
                // Wait for macOS to report the destination of this step before
                // sending another shortcut during the transition.
                for _ in 0..<15 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, CGEvent(source: nil)?.location == destination else { return }
                    guard let active = reload().first(where: {
                        $0.displayUUID == target.displayUUID && $0.isCurrent
                    }), active.id != previous else { continue }
                    current = active.id
                    break
                }
                if current == target.id { return }
                if current == previous { break }
            }
            log.notice("switch: cross-display shortcut did not reach the requested Space")
            NSSound.beep()
        }
    }

    // MARK: Another display

    /// In global top-left coordinates. nil if all displays share their Spaces.
    private static func displayArea(_ uuid: String) -> CGRect? {
        Displays.id(of: uuid).map(CGDisplayBounds)
    }

    private static var swiping: Task<Void, Never>?
    private static var restorePointer: (() -> Void)?

    /// Swipes `steps` Spaces to the right (left if negative), then checks where
    /// that ended and does the rest once more if needed.
    private static func swipe(to target: SpaceInfo, steps: Int, at point: CGPoint, reload: @escaping () -> [SpaceInfo]) {
        swiping?.cancel()
        swiping = Task { @MainActor in
            var left = steps, direction = 1
            for attempt in 0..<3 {
                log.notice("switch: \(left, privacy: .public) step(s) on another display, by swipe, attempt \(attempt, privacy: .public)")
                for _ in 0..<abs(left) {
                    guard !Task.isCancelled else { return }
                    await swipeOnce(left * direction > 0 ? 1 : -1, at: point)
                    try? await Task.sleep(for: .milliseconds(60))
                }
                try? await Task.sleep(for: .milliseconds(900))
                if Task.isCancelled { return }
                let now = reload().filter { $0.displayUUID == target.displayUUID }
                guard let from = now.firstIndex(where: \.isCurrent), let to = now.firstIndex(where: { $0.id == target.id }), from != to else { return }
                if abs(to - from) > abs(left) { direction = -direction } // went the other way
                left = to - from
            }
            log.notice("switch: still \(left, privacy: .public) step(s) away")
        }
    }

    /// A quick sideways trackpad swipe between Spaces, the way the Dock gets
    /// it: gesture events that aren't documented (found by looking at real
    /// ones, macOS 26). The Dock swipes the display they happen on.
    private static func swipeOnce(_ direction: Double, at point: CGPoint) async {
        func field(_ n: UInt32) -> CGEventField { CGEventField(rawValue: n)! }
        let tiny = Double(Float.leastNonzeroMagnitude)
        for (phase, progress) in [(1, 0.01), (2, 0.3), (2, 0.6), (4, 0.9)] as [(Int64, Double)] { // began, moved, ended
            guard !Task.isCancelled, let gesture = CGEvent(source: nil), let swipe = CGEvent(source: nil) else { return }
            let offset = progress * direction
            gesture.setIntegerValueField(field(55), value: 29) // event type: gesture
            gesture.setIntegerValueField(field(41), value: 33231)
            swipe.setIntegerValueField(field(55), value: 30) // Dock control
            swipe.setIntegerValueField(field(41), value: 33231)
            swipe.setIntegerValueField(field(110), value: 23) // swipe between Spaces
            swipe.setIntegerValueField(field(123), value: 1) // sideways
            swipe.setIntegerValueField(field(165), value: 1)
            swipe.setDoubleValueField(field(119), value: tiny)
            swipe.setDoubleValueField(field(139), value: tiny)
            swipe.setIntegerValueField(field(132), value: phase)
            swipe.setIntegerValueField(field(134), value: phase)
            swipe.setDoubleValueField(field(124), value: offset)
            swipe.setIntegerValueField(field(135), value: Int64(Float(offset).bitPattern))
            if phase == 4 { // speed when let go
                swipe.setDoubleValueField(field(129), value: 2 * direction)
                swipe.setDoubleValueField(field(130), value: 2 * direction)
            }
            gesture.location = point
            swipe.location = point
            swipe.post(tap: .cgSessionEventTap)
            gesture.post(tap: .cgSessionEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    // MARK: Shortcuts

    private static func desktopShortcut(for space: SpaceInfo) -> Shortcut? {
        guard space.kind == .desktop, (1...16).contains(space.index) else { return nil }
        return shortcut(id: 118 + space.index - 1)
    }

    static func desktopShortcutHint(for space: SpaceInfo) -> String? {
        let digitKeys: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        let modifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        guard (1...10).contains(space.index), let shortcut = desktopShortcut(for: space),
              shortcut.keyCode == digitKeys[space.index - 1],
              shortcut.flags.intersection(modifiers) == .maskControl else { return nil }
        return "⌃\(space.index % 10)"
    }

    /// Reads a Mission Control shortcut from com.apple.symbolichotkeys. Returns
    /// nil when it's turned off; `fallback` when the user never changed it.
    static func shortcut(id: Int, fallback: Shortcut? = nil) -> Shortcut? {
        let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        guard let entry = all[String(id)] as? [String: Any] else { return fallback }
        guard (entry["enabled"] as? Bool) ?? (entry["enabled"] as? Int == 1) else { return nil }
        guard let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Int], params.count >= 3
        else { return fallback }
        return Shortcut(keyCode: CGKeyCode(params[1]), flags: CGEventFlags(rawValue: UInt64(params[2])))
    }

    private static func post(_ shortcut: Shortcut) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: down)
            event?.flags = shortcut.flags
            event?.post(tap: .cghidEventTap)
        }
    }
}
