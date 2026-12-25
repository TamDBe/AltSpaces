import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// The Space switcher shortcut (⌥Tab by default) opens Mission Control with
/// its Spaces bar expanded, so you see macOS's own live desktop thumbnails
/// (with AltSpaces' names on them), the next Space highlighted. Like ⌘Tab,
/// while ⌥ is held each further Tab highlights the next Space (⇧Tab / ← previous, → next, 1–9 jump), and
/// releasing ⌥ goes to the highlighted one, so a single tap goes to the next
/// Space. Opened some other way, Mission Control stays open for the mouse.
///
/// Mission Control always shows the window overview too; macOS has no way to
/// open the Spaces bar on its own. The bar normally expands only when the
/// pointer touches it, so AltSpaces tells the Dock (and only the Dock) that
/// it did; the real pointer doesn't move. macOS 27 only believes the whole
/// system's pointer, so there it is reported in the bar and at once back.
///
/// The shortcut is a Carbon hot key: no Input Monitoring needed.
@MainActor
final class SpaceSwitcherController {
    enum Shortcut: String, CaseIterable, Identifiable {
        case optionTab, optionGrave, controlOptionTab
        var id: String { rawValue }
        var modifierTitle: String { self == .controlOptionTab ? "⌃⌥" : "⌥" }
        var keyTitle: String { self == .optionGrave ? "`" : "Tab" }
        var title: String { "\(modifierTitle) \(keyTitle)" }
        var keyCode: Int { self == .optionGrave ? kVK_ANSI_Grave : kVK_Tab }
        var carbonModifiers: Int { self == .controlOptionTab ? (optionKey | controlKey) : optionKey }
    }

    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "switcher")

    /// Whether Mission Control is open right now (from MissionControlLabel).
    var isMissionControlOpen: () -> Bool = { false }
    /// Called just before the shortcut opens Mission Control.
    var willOpen: () -> Void = {}
    /// The Mission Control overlay, which draws and activates the highlight.
    weak var bar: MissionControlLabel?
    /// Switches Space by id (fallback when the bar item can't be pressed).
    var switchTo: (SkyLight.SpaceID) -> Void = { _ in }

    private var hotKeyRef: EventHotKeyRef?
    private var extraRefs: [EventHotKeyRef] = []
    private var sessionRefs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    func start() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
            guard let event, let refcon else { return noErr }
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let me = Unmanaged<SpaceSwitcherController>.fromOpaque(refcon).takeUnretainedValue()
            let id = hotKey.id
            MainActor.assumeIsolated { me.hotKey(id) }
            return noErr
        }, 1, &spec, me, &handler)
        apply()
    }

    /// Re-reads the on/off switch and shortcut from Settings.
    func apply() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        extraRefs.forEach { UnregisterEventHotKey($0) }
        extraRefs.removeAll()
        endSession()
        guard SettingsStore.shared.spaceSwitcherEnabled else { return }
        let shortcut = SettingsStore.shared.spaceSwitcherShortcut
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4953_5357) /* ISSW */, id: 1)
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.carbonModifiers), id,
                                         GetApplicationEventTarget(), 0, &ref)
        hotKeyRef = ref
        Self.log.notice("switcher on \(shortcut.title, privacy: .public): \(status, privacy: .public)")
        var shiftRef: EventHotKeyRef?
        RegisterEventHotKey(UInt32(shortcut.keyCode), UInt32(shortcut.carbonModifiers | shiftKey),
                            EventHotKeyID(signature: OSType(0x4953_5357), id: 2), GetApplicationEventTarget(), 0, &shiftRef)
        if let shiftRef { extraRefs.append(shiftRef) }
    }

    /// Opened in any way: the thumbnail under the pointer gets the highlight.
    /// The keys only work once the shortcut has been used.
    func missionControlDidOpen() { startPolling() }
    func missionControlDidClose() { endSession() }

    private func hotKey(_ id: UInt32) {
        let open = isMissionControlOpen()
        switch id {
        case 1, 2:
            if open {
                startSessionIfNeeded()
                armed = true
                bar?.stepHighlight(id == 1 ? 1 : -1)
            } else {
                openMissionControl()
            }
        case 10: armed = true; bar?.stepHighlight(-1)
        case 11: armed = true; bar?.stepHighlight(1)
        case 20...28: armed = true; bar?.jumpHighlight(Int(id - 20))
        default: break
        }
    }

    private func openMissionControl() {
        willOpen()
        Self.log.notice("shortcut: open mission control")
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
        bar?.expectOpening()
        startSessionIfNeeded()
        armed = true // a single tap goes to the next Space, as ⌘Tab does
        // The shortcut needs ⌥ down. A quick tap may have let go of it while
        // Mission Control was being asked to open: have poll() notice that.
        modifierHeld = true
        expandBar(attempt: 0)
        stepWhenShown(since: CACurrentMediaTime())
    }

    /// The first press highlights the Space after the current one (wrapping),
    /// as soon as the bar shows its thumbnails.
    private func stepWhenShown(since start: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pollTimer != nil, let bar = self.bar, !bar.hasHighlight,
                      CACurrentMediaTime() - start < 2 else { self?.switchWhenShown = false; return }
                guard bar.knowsCurrent else { self.stepWhenShown(since: start); return }
                bar.stepHighlight(1)
                if self.switchWhenShown {
                    self.switchWhenShown = false
                    bar.activateHighlight { [weak self] space in self?.switchTo(space) }
                }
            }
        }
    }

    // MARK: Session (Mission Control open from the shortcut)

    private var pollTimer: Timer?
    private var modifierHeld = false
    /// A Tab/arrow/digit moved the highlight since ⌥ went down: releasing switches.
    private var armed = false
    private var lastPointer: CGPoint?
    /// ⌥ was let go before the first highlight showed: switch once it does.
    private var switchWhenShown = false

    /// ⌥+arrows and ⌥+1–9 are hot keys while the session lasts (they don't
    /// reach other apps). The modifier and the pointer are polled at 60 Hz:
    /// keyboard monitors get nothing while Mission Control is in front.
    private func startSessionIfNeeded() {
        startPolling()
        guard sessionRefs.isEmpty else { return }
        let mods = SettingsStore.shared.spaceSwitcherShortcut.carbonModifiers
        func add(_ key: Int, _ id: UInt32) {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: OSType(0x4953_5357), id: id),
                                GetApplicationEventTarget(), 0, &ref)
            if let ref { sessionRefs.append(ref) }
        }
        add(kVK_LeftArrow, 10)
        add(kVK_RightArrow, 11)
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (i, key) in digits.enumerated() { add(key, 20 + UInt32(i)) }
        modifierHeld = Self.modifierIsDown()
        armed = false
        installClickTap()
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        lastPointer = nil
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    // With ⌥ held, Mission Control treats a click on a thumbnail as an
    // option-click and doesn't switch. While the session lasts AltSpaces
    // catches those clicks and switches to that Space itself.
    private var clickTap: CFMachPort?
    private var clickSource: CFRunLoopSource?
    private var swallowNextMouseUp = false

    private func installClickTap() {
        guard clickTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<SpaceSwitcherController>.fromOpaque(refcon).takeUnretainedValue()
            let swallow = MainActor.assumeIsolated { me.handleClick(type: type, event: event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else {
            Self.log.error("click tap unavailable")
            return
        }
        clickTap = tap
        clickSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), clickSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeClickTap() {
        if let clickTap { CGEvent.tapEnable(tap: clickTap, enable: false) }
        if let clickSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), clickSource, .commonModes) }
        clickTap = nil
        clickSource = nil
        swallowNextMouseUp = false
    }

    /// Returns true to swallow the event.
    private func handleClick(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let clickTap { CGEvent.tapEnable(tap: clickTap, enable: true) }
            return false
        }
        if type == .leftMouseUp {
            defer { swallowNextMouseUp = false }
            return swallowNextMouseUp
        }
        guard type == .leftMouseDown, event.flags.contains(.maskAlternate),
              let bar, let target = bar.item(at: event.location), !bar.isCurrentDesktop(target) else { return false }
        Self.log.notice("option-click on bar item \(target.index, privacy: .public)")
        swallowNextMouseUp = true
        armed = false
        bar.setHighlight(target)
        bar.activateHighlight(optionClick: true) { [weak self] space in self?.switchTo(space) }
        return true
    }

    private static func modifierIsDown() -> Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let needControl = SettingsStore.shared.spaceSwitcherShortcut == .controlOptionTab
        return flags.contains(.maskAlternate) && (!needControl || flags.contains(.maskControl))
    }

    private func poll() {
        let held = Self.modifierIsDown()
        if modifierHeld && !held { modifierReleased() }
        modifierHeld = held
        // Hover: only when the pointer really moves.
        guard !isNudging, let point = CGEvent(source: nil)?.location else { return }
        if let last = lastPointer, hypot(point.x - last.x, point.y - last.y) > 1 {
            if bar?.hover(at: point) == true, held, !sessionRefs.isEmpty { armed = true }
        }
        lastPointer = point
    }

    /// ⌥ released: go to the highlighted Space if the keys (or the pointer)
    /// chose one while it was held (the shortcut itself does). Otherwise
    /// Mission Control stays open.
    private func modifierReleased() {
        defer { armed = false }
        Self.log.notice("modifier released, armed: \(self.armed, privacy: .public)")
        guard armed, let bar else { return }
        guard bar.hasHighlight else { switchWhenShown = true; return }
        bar.activateHighlight { [weak self] space in self?.switchTo(space) }
    }

    private func endSession() {
        sessionRefs.forEach { UnregisterEventHotKey($0) }
        sessionRefs.removeAll()
        pollTimer?.invalidate()
        pollTimer = nil
        removeClickTap()
        armed = false
        switchWhenShown = false
        modifierHeld = false
    }

    /// Makes the Spaces bar show the desktop thumbnails, as it does when the
    /// pointer touches it: tells the Dock alone that the pointer moved there.
    /// The real pointer stays where it is. (For macOS 27 see nudgeBar.)
    private func expandBar(attempt: Int) {
        guard !MissionControlTree.isInWindowManager else { nudgeBar(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.25 : 0.12)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pollTimer != nil, self.bar?.isExpanded != true else { return }
                if let point = self.barCenter(),
                   let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first {
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point,
                            mouseButton: .left)?.postToPid(dock.processIdentifier)
                    Self.log.notice("asked the Dock to expand the bar, attempt \(attempt, privacy: .public)")
                }
                if attempt < 8 { self.expandBar(attempt: attempt + 1) }
            }
        }
    }

    /// How long after Mission Control opened (macOS 27) the bar expands when the
    /// pointer comes: not while it still opens. Measured on 27.3.1: never up to
    /// 0.38 s after its windows appeared, always from 0.42 s.
    private static let barReady: CFTimeInterval = 0.45

    /// macOS 27: tells it that the pointer touched the bar, once it listens. A
    /// second time only if that came to nothing.
    private func nudgeBar(opened: CFTimeInterval? = nil, nudges: Int = 0, started: CFTimeInterval = CACurrentMediaTime()) {
        let now = CACurrentMediaTime()
        let opened = opened ?? (isMissionControlOpen() ? now : nil)
        var wait = 1.0 / 60, nudges = nudges
        if let opened {
            let due = opened + Self.barReady + Double(nudges) * 0.3 - now
            if due > 0 {
                wait = due
            } else {
                guard bar?.isExpanded != true, nudges < 2 else { return }
                if let point = barCenter(), touchBar(at: point) { nudges += 1 } else { wait = 0.1 }
            }
        }
        guard now - started < 3 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pollTimer != nil, self.bar?.isExpanded != true else { return }
                self.nudgeBar(opened: opened, nudges: nudges, started: started)
            }
        }
    }

    /// Reports the pointer in the bar and right back where it is. Events sent to
    /// WindowManager alone do nothing, so the system does take it to be there for
    /// up to 3 ms, which may be just when a frame is drawn: the pointer is hidden
    /// a frame before, until a frame after.
    private func touchBar(at point: CGPoint) -> Bool {
        guard !isNudging, !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return false }
        isNudging = true
        let isHidden = SkyLight.hidePointer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            if !CGEventSource.buttonState(.combinedSessionState, button: .left), let before = CGEvent(source: nil)?.location {
                for place in [point, before] {
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place,
                            mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                Self.log.notice("nudged the bar to expand it")
            }
            // Whatever else happens. (Should AltSpaces quit, macOS shows it.)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                MainActor.assumeIsolated {
                    if isHidden { SkyLight.showPointer() }
                    self?.lastPointer = nil // not a move of the user's
                    self?.isNudging = false
                }
            }
        }
        return true
    }
    private var isNudging = false

    /// Middle of Mission Control's Spaces bar, in global (top-left) coordinates.
    private func barCenter() -> CGPoint? {
        guard let root = MissionControlTree.root else { return nil }
        var other: CGPoint?
        var queue: [(AXUIElement, Int, CGDirectDisplayID?)] = [(root, 0, nil)]
        while !queue.isEmpty {
            let (element, depth, above) = queue.removeFirst()
            let display = above ?? Displays.id(ofMissionControlPart: element)
            var ident: AnyObject?
            AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &ident)
            if (ident as? String) == "mc.spaces", let frame = Self.frame(element), frame.width > 0 {
                let center = CGPoint(x: frame.midX, y: frame.minY + min(frame.height, 40) / 2)
                if bar?.isOnWorkingDisplay(display, frame) ?? true { return center }
                if other == nil { other = center } // another display's bar
            }
            var kids: AnyObject?
            if depth < 4, AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &kids) == .success,
               let children = kids as? [AXUIElement] {
                queue += children.map { ($0, depth + 1, display) }
            }
        }
        return other
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        var p: AnyObject?, z: AnyObject?
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &z) == .success
        else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(z as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }
}
