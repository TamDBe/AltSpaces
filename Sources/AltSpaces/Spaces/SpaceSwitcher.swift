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
/// display it swipes there instead, which leaves the pointer where it is. macOS 27
/// ignores such swipes, so there it picks the Space in Mission Control.
@MainActor
enum SpaceSwitcher {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "switch")

    struct Shortcut { let keyCode: CGKeyCode; let flags: CGEventFlags }

    /// `reload` reads the Spaces as they are now.
    static func switchTo(_ target: SpaceInfo, reload: @escaping () -> [SpaceInfo]) {
        requests.begin { _ in start(target, reload: reload) }
    }

    /// The user is choosing a Space in Mission Control. That counts now.
    static func handOver() { requests.handOver() }

    private static let requests = SwitchRequests()

    /// Returns what's left to do, for `requests`.
    private static func start(_ target: SpaceInfo, reload: @escaping () -> [SpaceInfo]) -> SwitchRequests.Work? {
        let stepsLeft: () -> Int? = {
            let onDisplay = reload().filter { $0.displayUUID == target.displayUUID }
            guard let from = onDisplay.firstIndex(where: \.isCurrent), let to = onDisplay.firstIndex(where: { $0.id == target.id }) else { return nil }
            return to - from
        }
        guard let delta = stepsLeft(), delta != 0 else { return nil }

        if let direct = desktopShortcut(for: target) {
            log.notice("switch to desktop \(target.index, privacy: .public) via its shortcut")
            post(direct)
            // Until it slid there, another switch would take the old Space for the current one.
            return { _ in await SpaceSteps.waits { stepsLeft() == 0 } }
        }
        if let area = displayArea(target.displayUUID), let pointer = CGEvent(source: nil)?.location, !area.contains(pointer) {
            if MissionControlTree.isInWindowManager {
                return { request in
                    if await SpaceProvisioner.selectInMissionControl(target, for: request, reload: reload) || request.isCancelled { return }
                    log.error("Mission Control did not switch to the requested Space")
                    NSSound.beep()
                }
            }
            let center = CGPoint(x: area.midX, y: area.midY)
            let swipes = SpaceSteps(stepsLeft: stepsLeft, step: { await swipeOnce(Double($0), at: center) }, interval: 0.06, attempts: 3)
            return { request in
                let left = await swipes.run(for: request)
                log.notice("switch on another display, by swipe: \(left ?? 0, privacy: .public) step(s) left, cancelled: \(request.isCancelled, privacy: .public)")
            }
        }
        guard stepShortcut(delta) != nil else {
            log.notice("switch: Move left/right a space shortcuts are turned off")
            NSSound.beep()
            return nil
        }
        log.notice("switch: \(abs(delta), privacy: .public) step(s) \(delta < 0 ? "left" : "right", privacy: .public)")
        let keys = SpaceSteps(stepsLeft: stepsLeft, step: { direction in
            if let shortcut = stepShortcut(direction) { post(shortcut) }
        }, interval: 0.12, attempts: 1)
        return { request in
            try? await Task.sleep(for: .milliseconds(120))
            await keys.run(for: request)
        }
    }

    // MARK: Another display

    /// In global top-left coordinates. nil if all displays share their Spaces.
    private static func displayArea(_ uuid: String) -> CGRect? {
        Displays.id(of: uuid).map(CGDisplayBounds)
    }

    /// A quick sideways trackpad swipe between Spaces, the way the Dock gets
    /// it: gesture events that aren't documented (found by looking at real
    /// ones, macOS 26). The Dock swipes the display they happen on.
    private static func swipeOnce(_ direction: Double, at point: CGPoint) async {
        func field(_ n: UInt32) -> CGEventField { CGEventField(rawValue: n)! }
        let tiny = Double(Float.leastNonzeroMagnitude)
        for (phase, progress) in [(1, 0.01), (2, 0.3), (2, 0.6), (4, 0.9)] as [(Int64, Double)] { // began, moved, ended
            guard let gesture = CGEvent(source: nil), let swipe = CGEvent(source: nil) else { return }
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

    /// "Move left a space" or "Move right a space".
    private static func stepShortcut(_ direction: Int) -> Shortcut? {
        shortcut(id: direction < 0 ? 79 : 81, fallback: Shortcut(
            keyCode: direction < 0 ? 123 : 124, flags: [.maskControl, .maskSecondaryFn]))
    }

    private static func desktopShortcut(for space: SpaceInfo) -> Shortcut? {
        guard space.kind == .desktop, (1...16).contains(space.index) else { return nil }
        return shortcut(id: 118 + space.index - 1)
    }

    /// "⌃1" and so on, only if that shortcut is on and still the usual one.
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
