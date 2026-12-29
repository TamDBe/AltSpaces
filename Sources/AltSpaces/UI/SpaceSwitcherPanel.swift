import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

/// What the shortcut needs of Mission Control's Spaces bar.
@MainActor
protocol ShortcutBar: AnyObject {
    typealias Target = MissionControlLabel.Target
    var isOpen: Bool { get }
    var isGone: Bool { get }
    var isClosing: Bool { get }
    var vanishedAt: CFTimeInterval { get }
    var isExpanded: Bool { get }
    var knowsCurrent: Bool { get }
    var hasHighlight: Bool { get }
    func expectOpening(until end: CFTimeInterval)
    func takeAsClosed()
    func whenGone(_ body: @escaping () -> Void)
    func stepHighlight(_ delta: Int)
    func jumpHighlight(_ index: Int)
    func setHighlight(_ target: Target)
    func hover(at point: CGPoint) -> Bool
    func item(at point: CGPoint) -> Target?
    func isCurrentDesktop(_ target: Target) -> Bool
    func isOnWorkingDisplay(_ display: CGDirectDisplayID?, _ frame: CGRect) -> Bool
    func activateHighlight(optionClick: Bool, fallback: @escaping (SkyLight.SpaceID) -> Void)
}

extension MissionControlLabel: ShortcutBar {}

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
/// it did (on macOS 27 WindowManager, see SpacesBarTouch); the real pointer
/// doesn't move.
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
    /// Called as the shortcut is used.
    var willStep: () -> Void = {}
    /// Called just before the shortcut opens Mission Control.
    var willOpen: () -> Void = {}
    /// The Mission Control overlay, which draws and activates the highlight.
    weak var bar: (any ShortcutBar)?
    /// What it does outside of the app; tests do without.
    struct Outside {
        var modifierIsDown: @MainActor () -> Bool = SpaceSwitcherController.modifierIsDown
        var toggleMissionControl: @MainActor () -> Void = {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
        }
        /// Takes keys and clicks, and touches the bar.
        var takesInput = true
    }
    private let outside: Outside
    init(outside: Outside = Outside()) { self.outside = outside }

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
            MainActor.assumeIsolated { me.pressed(id) }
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
    func missionControlDidClose() {
        let closed = session
        endSession()
        closedSession = closed
    }

    /// A shortcut was pressed. Without access it can't do anything, so say why.
    private func pressed(_ id: UInt32) {
        if !isMissionControlOpen(), !Accessibility.isTrusted {
            DispatchQueue.main.async { MainActor.assumeIsolated { Accessibility.explainIfNeeded() } }
            return
        }
        hotKey(id)
    }

    func hotKey(_ id: UInt32) {
        willStep()
        let open = isMissionControlOpen()
        pointerRest = CGEvent(source: nil)?.location
        // Pressed again before there is a highlight to move.
        if let due = stepsDue, [1, 2, 10, 11].contains(id) {
            stepsDue = due + ([1, 11].contains(id) ? 1 : -1)
            return
        }
        switch id {
        case 1, 2:
            let step = id == 1 ? 1 : -1
            if open, MissionControlTree.isInWindowManager {
                pressedWhileOpen(step: step)
            } else if open {
                startSessionIfNeeded()
                armed = true
                bar?.stepHighlight(step)
            } else {
                openMissionControl(step: step)
            }
        case 10: armed = true; bar?.stepHighlight(-1)
        case 11: armed = true; bar?.stepHighlight(1)
        case 20...28: armed = true; bar?.jumpHighlight(Int(id - 20))
        default: break
        }
    }

    /// macOS 27: Mission Control is open, as far as we know.
    private func pressedWhileOpen(step: Int) {
        guard let bar else { return }
        guard !bar.isClosing else { openMissionControl(step: step, isClosing: true); return }
        startSessionIfNeeded()
        armed = true
        modifierHeld = true // as in openMissionControl
        if bar.isExpanded || bar.hasHighlight {
            bar.stepHighlight(step)
        } else { // opened some other way, it only shows titles
            stepsDue = step
            stepWhenShown(since: CACurrentMediaTime(), in: session)
        }
        if !bar.isExpanded, touchesSince == 0 { expandBar(attempt: 0) }
        openIfGone(step: step, pressed: CACurrentMediaTime(), in: session)
    }

    /// Closing, Mission Control looks open for another 0.13 s. If it is gone right
    /// after the press, and not by what was done since, the press was to open it.
    private func openIfGone(step: Int, pressed: CFTimeInterval, in session: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let bar = self.bar, bar.vanishedAt < pressed, CACurrentMediaTime() - pressed < 0.2 else { return }
                // Others may have noticed the closing first, which ends the session.
                let hasClosed = self.closedSession == session && self.session == session + 1 && self.pollTimer == nil
                guard hasClosed || self.isGoingOn(session) && bar.isOpen else { return }
                guard hasClosed || bar.isGone else { self.openIfGone(step: step, pressed: pressed, in: session); return }
                self.openMissionControl(step: step, isClosing: true)
            }
        }
    }

    /// `step`: which way the first highlight goes. (Before macOS 27 always forward.)
    /// `isClosing`: it is still open, but closing (macOS 27).
    private func openMissionControl(step: Int, isClosing: Bool = false) {
        let open = { [weak self] in
            guard let self else { return }
            self.willOpen()
            Self.log.notice("shortcut: open mission control\(isClosing ? " again" : "", privacy: .public)")
            self.outside.toggleMissionControl()
            self.bar?.expectOpening(until: CACurrentMediaTime() + 1.5)
            if MissionControlTree.isInWindowManager { self.askAgain(tries: 2, in: self.session) }
        }
        if isClosing { bar?.takeAsClosed() } else { open() } // ends the last session, if it still goes on
        startSessionIfNeeded()
        armed = true // a single tap goes to the next Space, as ⌘Tab does
        // The shortcut needs ⌥ down. A quick tap may have let go of it while
        // Mission Control was being asked to open: have poll() notice that.
        modifierHeld = true
        if MissionControlTree.isInWindowManager { stepsDue = step }
        guard isClosing else { showHighlight(); return }
        let session = self.session
        bar?.whenGone { [weak self] in
            guard let self, self.isGoingOn(session) else { return }
            open()
            self.showHighlight()
        }
    }

    /// macOS 27 now and then drops the request, as while it slides to another
    /// Space (seen on 27.3.1). Otherwise Mission Control is there within 0.6 s,
    /// mostly 0.1 s; asked twice, it would close again.
    private func askAgain(tries: Int, in session: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, tries > 0, self.isGoingOn(session), self.pollTimer != nil,
                      let bar = self.bar, !bar.isOpen, bar.isGone else { return }
                Self.log.notice("shortcut: mission control didn't open, asking again")
                self.outside.toggleMissionControl()
                bar.expectOpening(until: CACurrentMediaTime() + 1.5)
                self.askAgain(tries: tries - 1, in: session)
            }
        }
    }

    /// Mission Control was asked to open: expands its bar and highlights a Space.
    private func showHighlight() {
        expandBar(attempt: 0)
        stepWhenShown(since: CACurrentMediaTime(), in: session)
    }

    /// The first press highlights the Space after the current one (wrapping),
    /// as soon as the bar shows its thumbnails.
    private func stepWhenShown(since start: CFTimeInterval, in session: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isGoingOn(session) else { return }
                guard self.pollTimer != nil, let bar = self.bar, !bar.hasHighlight,
                      CACurrentMediaTime() - start < (MissionControlTree.isInWindowManager ? 3 : 2) else {
                    let isLate = self.pollTimer != nil && self.bar?.hasHighlight == false && session == self.session
                    self.switchWhenShown = false
                    self.stepsDue = nil
                    if isLate, !MissionControlTree.isInWindowManager {
                        Self.log.error("Mission Control did not show its thumbnails in time")
                        NSSound.beep()
                        self.endSession()
                        if self.isMissionControlOpen() { self.startPolling() } // the pointer still highlights
                    }
                    // It never opened: gives ⌥+arrows and digits back.
                    if MissionControlTree.isInWindowManager, self.bar?.isOpen == false { self.endSession() }
                    return
                }
                guard bar.knowsCurrent else { self.stepWhenShown(since: start, in: session); return }
                bar.stepHighlight(self.stepsDue ?? 1)
                self.stepsDue = nil
                if self.switchWhenShown {
                    self.switchWhenShown = false
                    bar.activateHighlight(optionClick: false) { [weak self] space in self?.switchTo(space) }
                }
            }
        }
    }

    // MARK: Session (Mission Control open from the shortcut)

    /// Counts the sessions. What was put off in an earlier one is dropped.
    private var session = 0
    /// The last one that ended because Mission Control closed.
    private var closedSession: Int?
    /// (Before macOS 27 any will do, as ever.)
    private func isGoingOn(_ session: Int) -> Bool { session == self.session || !MissionControlTree.isInWindowManager }

    private var pollTimer: Timer?
    /// The shortcut has been used, so its other keys work too.
    private var hasKeys = false
    private var modifierHeld = false
    /// A Tab/arrow/digit moved the highlight since ⌥ went down: releasing switches.
    private var armed = false
    private var lastPointer: CGPoint?
    /// ⌥ was let go before the first highlight showed: switch once it does.
    private var switchWhenShown = false
    /// How far that highlight goes, once it shows. (macOS 27)
    private var stepsDue: Int?
    /// Where the pointer was at the last key press. On macOS 27 a hand resting on
    /// the mouse doesn't take the highlight back from the keys.
    private var pointerRest: CGPoint?

    /// ⌥+arrows and ⌥+1–9 are hot keys while the session lasts (they don't
    /// reach other apps). The modifier and the pointer are polled at 60 Hz:
    /// keyboard monitors get nothing while Mission Control is in front.
    private func startSessionIfNeeded() {
        startPolling()
        guard !hasKeys else { return }
        hasKeys = true
        modifierHeld = outside.modifierIsDown()
        armed = false
        guard outside.takesInput else { return }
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
        if let clickTap {
            CGEvent.tapEnable(tap: clickTap, enable: false)
            if MissionControlTree.isInWindowManager { CFMachPortInvalidate(clickTap) } // or it lingers, turned off
        }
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

    static func modifierIsDown() -> Bool {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let needControl = SettingsStore.shared.spaceSwitcherShortcut == .controlOptionTab
        return flags.contains(.maskAlternate) && (!needControl || flags.contains(.maskControl))
    }

    private func poll() {
        let held = outside.modifierIsDown()
        if modifierHeld && !held { modifierReleased() }
        modifierHeld = held
        // Hover: only when the pointer really moves.
        guard let point = CGEvent(source: nil)?.location else { return }
        if MissionControlTree.isInWindowManager, let rest = pointerRest {
            if hypot(point.x - rest.x, point.y - rest.y) > 6 { pointerRest = nil } else { lastPointer = point; return }
        }
        if let last = lastPointer, hypot(point.x - last.x, point.y - last.y) > 1 {
            if bar?.hover(at: point) == true, held, hasKeys { armed = true }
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
        bar.activateHighlight(optionClick: false) { [weak self] space in self?.switchTo(space) }
    }

    func endSession() {
        session += 1
        if touchesSince != 0 {
            touchesSince = 0
            barTouch.end()
        }
        sessionRefs.forEach { UnregisterEventHotKey($0) }
        sessionRefs.removeAll()
        hasKeys = false
        pollTimer?.invalidate()
        pollTimer = nil
        removeClickTap()
        armed = false
        switchWhenShown = false
        stepsDue = nil
        pointerRest = nil
        modifierHeld = false
    }

    /// Makes the Spaces bar show the desktop thumbnails, as it does when the
    /// pointer touches it: tells the Dock alone that the pointer moved there.
    /// The real pointer stays where it is. (For macOS 27 see touchBar.)
    private func expandBar(attempt: Int) {
        guard outside.takesInput else { return }
        guard !MissionControlTree.isInWindowManager else { touchBar(); return }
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

    private let barTouch = SpacesBarTouch()
    /// How long after Mission Control opened (macOS 27) the bar may first expand:
    /// not while it still opens. Measured on 27.3.1: never up to 0.38 s after
    /// its windows appeared, always from 0.42 s.
    private static let barReady: CFTimeInterval = 0.34

    /// The touching going on, if any. Opened again quickly, that for the last time ends.
    private var touchesSince: CFTimeInterval = 0

    /// macOS 27: tells it that the pointer touched the bar, until it listens.
    private func touchBar(opened: CFTimeInterval? = nil, started: CFTimeInterval = CACurrentMediaTime()) {
        if opened == nil { touchesSince = max(touchesSince, started) }
        let now = CACurrentMediaTime()
        let opened = opened ?? (isMissionControlOpen() ? now : nil)
        var wait = 1.0 / 60
        if let opened {
            wait = opened + Self.barReady - now
            if wait <= 0 {
                wait = 0.012
                if let point = barCenter(), !barTouch.touch(at: point) { Self.log.error("can't reach the Spaces bar") }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.touchesSince == started else { return }
                guard self.pollTimer != nil, self.bar?.isExpanded != true, CACurrentMediaTime() - started < 3 else {
                    self.barTouch.end()
                    self.touchesSince = 0
                    return
                }
                self.touchBar(opened: opened, started: started)
            }
        }
    }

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
