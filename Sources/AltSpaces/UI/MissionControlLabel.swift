import AppKit
import ApplicationServices
import SwiftUI
import os

/// Shows AltSpaces' names on the thumbnails in Mission Control's Spaces bars, one
/// bar per display, plus the Space shortcut's highlight.
///
/// Detection: the Dock posts accessibility notifications when Mission Control
/// opens ("AXExposeShowAllWindows") and closes ("AXExposeExit"). If those can't
/// be observed, fall back to watching for the Dock's full-screen Mission Control
/// window (layer 18), which only exists while it is open. On macOS 27 Mission
/// Control is open while WindowManager has a Spaces bar. When to look is told by
/// new windows and by WindowManager (see MissionControlAnnouncements).
///
/// The Dock only says so once its opening animation is over, though. The window
/// server tells right as it starts (see openEarly), so names come in with the bar.
@MainActor
final class MissionControlLabel {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "missioncontrol")

    /// The display you're working on: the shortcut's keys act on its bar.
    var workingDisplay: () -> String? = { nil }
    /// Finds the screen for a display's UUID.
    var screenForDisplay: (String) -> NSScreen? = { _ in nil }

    /// macOS 27: gives what shows the name on a fullscreen Space itself, and hides it.
    var revealsName: (SkyLight.SpaceID) -> @Sendable () -> Void = { _ in {} }
    /// macOS 27: some app has new windows.
    var windowsCreated: () -> Void = {}
    var hideName: (SkyLight.SpaceID) -> Void = { _ in }

    /// Keeps the highlight on its thumbnail on macOS 27; nil before that, where
    /// SpacesBarOverlay moves them itself.
    private let follower = MissionControlTree.isInWindowManager ? ThumbnailFollower() : nil

    private var observer: AXObserver?
    private var pollTimer: Timer?
    private var dockObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private(set) var isOpen = false
    /// Called when Mission Control opens, however that happened.
    var didOpen: () -> Void = {}
    /// Called when what looked like Mission Control opening wasn't.
    var didNotOpen: () -> Void = {}
    /// Called when Spaces were added or removed while Mission Control is open.
    var spacesChanged: () -> Void = {}
    /// macOS 27: a thumbnail may be dragged from now on (true), or was let go.
    var thumbnailGrabbed: (Bool) -> Void = { _ in }
    /// Called when Mission Control closes.
    var didClose: () -> Void = {}

    func start() {
        attach()
        if !Accessibility.isTrusted { attachOnceAllowed() }
        follower?.onChange = { [weak self] in self?.thumbnailsChanged() }
        follower?.onGrab = { [weak self] in self?.thumbnailGrabbed($0) }
        if follower != nil {
            warmUp()
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.warmUp() } }
        }
        SkyLight.onSpaceCreated { [weak self] time in
            guard let self else { return }
            guard !self.isOpen else { self.watchForNewSpace(since: time); return }
            // Before anything else: what's behind the app is about to show.
            let fullscreen = self.fullscreenDisplays()
            if !fullscreen.isEmpty { self.opensFromFullscreen(Set(fullscreen.keys)) }
            self.openEarly(since: time)
        }
        // The Dock restarts now and then; re-attach when it does.
        dockObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.apple.dock" else { return }
            MainActor.assumeIsolated {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self?.attach() } }
            }
        }
    }

    /// The first time a window is shown, what is drawn in it may be held back for
    /// half a second (measured on macOS 27.3.1). So shows the overlays once,
    /// empty and transparent, long before they are needed.
    private func warmUp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOpen, self.follower?.isRunning == false else { return }
                self.prepareBars()
                let generation = self.generation
                for bar in self.bars {
                    if !MissionControlTree.isInWindowManager { bar.window.alphaValue = 0 }
                    bar.orderFront()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MainActor.assumeIsolated {
                        guard self.generation == generation, !self.isOpen else { return }
                        self.bars.forEach { $0.leave() }
                    }
                }
            }
        }
    }

    /// The Dock tells us nothing without Accessibility access. Once that is
    /// allowed, starts listening without a restart.
    private func attachOnceAllowed() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard Accessibility.isTrusted, !self.isOpen else { self.attachOnceAllowed(); return }
                Self.log.notice("Accessibility allowed")
                self.attach()
            }
        }
    }

    /// The active Space changed or was renamed: keep the shown name current.
    func refresh() {
        trackedAt = 0
        if isOpen { track() }
    }

    // MARK: Detection

    private func attach() {
        observer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        if MissionControlTree.isInWindowManager {
            // The Dock accepts an observer, then stays silent. Mission Control
            // opens with new windows, and WindowManager announces it, which isn't
            // documented. The timer runs until it has, and again if it fails to.
            SkyLight.onWindowCreated { [weak self] in
                self?.lookForSpacesBar()
                self?.windowsCreated()
            }
            listen()
            return
        }
        // Without access the Dock tells nothing; attachOnceAllowed comes back here.
        guard Accessibility.isTrusted,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let me = Unmanaged<MissionControlLabel>.fromOpaque(refcon).takeUnretainedValue()
            let name = notification as String
            MainActor.assumeIsolated { me.handle(name) }
        }
        var ok = AXObserverCreate(dock.processIdentifier, callback, &created) == .success
        if ok, let created {
            let element = AXUIElementCreateApplication(dock.processIdentifier)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            var added = 0
            for name in ["AXExposeShowAllWindows", "AXExposeShowFrontWindows", "AXExposeShowDesktop", "AXExposeExit"] {
                let result = AXObserverAddNotification(created, element, name as CFString, refcon)
                if result == .success { added += 1 }
                Self.log.notice("observe \(name, privacy: .public): \(result.rawValue, privacy: .public)")
            }
            ok = added == 4
            if ok {
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
                observer = created
            }
        }
        if !ok {
            Self.log.notice("Dock notifications unavailable; watching Dock windows instead")
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
            pollTimer?.tolerance = 0.05
        }
    }

    private var announcements: MissionControlAnnouncements?
    /// The WindowManager that was asked to announce them, whether it does or not.
    private var listenedTo: pid_t?
    private var trust = MissionControlAnnouncements.Trust()
    /// When Mission Control was last seen to open.
    private var openedAt: CFTimeInterval = 0

    /// macOS 27: (re)starts listening to WindowManager. Until that has proven to
    /// work, looks for Mission Control all the time as well.
    private func listen() {
        announcements?.stop()
        announcements = nil
        trust = .init()
        updatePolling()
        guard let owner = MissionControlTree.owner else { return }
        listenedTo = owner.processIdentifier
        guard Accessibility.isTrusted else { return } // attachOnceAllowed comes back here
        announcements = MissionControlAnnouncements(of: owner) { [weak self] event in
            guard let self else { return }
            let time = CACurrentMediaTime()
            self.trust.heard(event, at: time)
            self.updatePolling()
            guard event != .closes else { self.announcedLook.stop(); return }
            // It is told before the bar is there. If it still counts as open from
            // before, goes on until that has been noticed to be over.
            self.announcedLook.start(for: 1) { [weak self] in
                guard let self else { return true }
                self.lookForSpacesBar()
                return self.isOpen && self.openedAt >= time
            }
        }
    }

    private let announcedLook = MissionControlAnnouncements.Repeater()

    private func updatePolling() {
        guard trust.isEarned == (pollTimer != nil) else { return }
        Self.log.notice("looking for Mission Control all the time: \(!self.trust.isEarned, privacy: .public)")
        pollTimer?.invalidate()
        pollTimer = nil
        guard !trust.isEarned else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookForSpacesBar() }
        }
        pollTimer?.tolerance = 0.05
    }

    /// Open, but the Dock hasn't said so yet.
    private var awaitsConfirmation = false
    /// When the opening animation started.
    private var openingSince: CFTimeInterval?

    /// Opening Mission Control starts with the window server making a Space for
    /// it. Others are made now and then too (a new desktop, an app going
    /// fullscreen), so see if the Dock has a Spaces bar now.
    private func openEarly(since time: CFTimeInterval) {
        guard !isOpen else { return }
        guard observer != nil || MissionControlTree.isInWindowManager, CACurrentMediaTime() - time < 0.2 else { didNotOpen(); return }
        guard hasSpacesBar() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
                MainActor.assumeIsolated { self?.openEarly(since: time) }
            }
            return
        }
        Self.log.notice("opening, noticed after \(Int((CACurrentMediaTime() - time) * 1000), privacy: .public) ms")
        openingSince = time
        setOpen(true)
        guard !MissionControlTree.isInWindowManager else { return } // seeing the bar is all there is
        awaitsConfirmation = true
        let generation = self.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, self.awaitsConfirmation, self.generation == generation else { return }
                Self.log.notice("not Mission Control after all")
                self.setOpen(false)
                self.didNotOpen()
            }
        }
    }

    /// WindowManager, kept between looks; looked up again after it restarts.
    private var watchedRoot: AXUIElement?

    /// May run all the time on macOS 27, so it asks one thing only: WindowManager
    /// has no accessibility elements at all while Mission Control is closed.
    private func lookForSpacesBar() {
        guard !isOpen, !awaitsGone else { return }
        if let owner = MissionControlTree.owner, owner.processIdentifier != listenedTo { listen() } // it restarted
        if watchedRoot == nil { watchedRoot = MissionControlTree.root }
        guard let root = watchedRoot else { return }
        guard let count = MissionControlTree.childCount(of: root) else { watchedRoot = nil; return }
        guard count > 0, hasSpacesBar() else { return }
        Self.log.notice("Spaces bar found: open")
        setOpen(true)
    }

    /// The shortcut is opening Mission Control: look closely, to have the names
    /// up at once. (Before macOS 27 the Dock tells.)
    func expectOpening(until end: CFTimeInterval = CACurrentMediaTime() + 1.5) {
        guard MissionControlTree.isInWindowManager, !isOpen else { return }
        expectsThumbnails = CACurrentMediaTime() < end
        guard expectsThumbnails else { return }
        if hasSpacesBar() { setOpen(true); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            MainActor.assumeIsolated { self?.expectOpening(until: end) }
        }
    }

    /// The shortcut opened Mission Control (macOS 27), so the bar is about to
    /// expand: a highlight on its titles would only show for a moment.
    private var expectsThumbnails = false

    /// macOS 27: when something was last done that closes Mission Control.
    private(set) var vanishedAt: CFTimeInterval = 0
    /// It is closing, by something we saw being done. (Other ways only show once
    /// the bar is gone.)
    var isClosing: Bool { isOpen && CACurrentMediaTime() - vanishedAt < 0.6 }
    /// Taken as closed, though it is still there for a moment.
    private var awaitsGone = false
    /// WindowManager has no elements at all once Mission Control is closed.
    var isGone: Bool { (watchedRoot ?? MissionControlTree.root).flatMap(MissionControlTree.childCount) == 0 }

    /// macOS 27: takes Mission Control, which is closing, as closed. Call
    /// `whenGone` next.
    func takeAsClosed() {
        if isOpen { setOpen(false) }
        awaitsGone = true
    }

    /// Goes on once it is gone.
    func whenGone(_ body: @escaping () -> Void) { waitUntilGone(until: CACurrentMediaTime() + 0.5, body) }

    private func waitUntilGone(until end: CFTimeInterval, _ body: @escaping () -> Void) {
        guard !isGone, CACurrentMediaTime() < end else {
            awaitsGone = false
            body()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            MainActor.assumeIsolated { self?.waitUntilGone(until: end, body) }
        }
    }

    /// When the Spaces bar was last seen, and last looked for (macOS 27).
    private var barSeen: CFTimeInterval = 0
    private var barSought: CFTimeInterval = 0
    /// When all its elements were last searched for the bar.
    private var barSearched: CFTimeInterval = 0

    /// Closed once there has been no Spaces bar for a moment: it may only be
    /// rebuilt as a Space is added or removed.
    private func closedUnannounced() -> Bool {
        let now = CACurrentMediaTime()
        guard MissionControlTree.isInWindowManager, now - barSought > 0.05 else { return false }
        barSought = now
        // Mostly a single question will do: WindowManager has no elements at
        // all once Mission Control is closed.
        if now - barSearched > 0.5 || now - barSeen > 0.06 {
            barSearched = now
            if hasSpacesBar() { barSeen = now }
        } else if let watchedRoot, let count = MissionControlTree.childCount(of: watchedRoot), count > 0 {
            barSeen = now
        }
        return now - barSeen > 0.12
    }

    private var barWatch: BarWatch?
    /// Clicked to add or close a Space, and the thumbnails haven't set off yet.
    var awaitsThumbnails: Bool { barWatch?.isDue ?? false }

    /// Pressed on a + button or a thumbnail's close button: the thumbnails set
    /// off as the Dock handles the click. Meanwhile it answers nobody, so its
    /// first answer after that tells when.
    private func watchBar(pressedAt point: CGPoint) {
        guard follower == nil else { return }
        barWatch?.stop()
        barWatch = nil
        guard let bar = bars.first(where: { $0.area.contains(point) }), let list = bar.list,
              let bottom = bar.items.filter(\.isThumbnail).map(\.rect.maxY).max(), point.y < bar.area.minY + bottom else { return }
        var dock: pid_t = 0
        AXUIElementGetPid(list, &dock)
        let adds = addButtonFrame(bar).map { $0.insetBy(dx: -20, dy: -20).contains(point) } ?? false
        guard adds || pressOutcome?.closes != true else { return }
        closing = adds ? nil : pressOutcome?.target.flatMap { target in bar.items.first { $0.index == target.index }?.key }
        let move = closing.flatMap { key in closedUp(bar, without: key).flatMap { bar.overlay.prepareMove(to: $0, without: key) } }
        closingMove = move
        barWatch = BarWatch(list: list, dock: dock, count: bar.elements.count, adds: adds) { [weak self] began in
            move?.go(began: began)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.closeUp(began: began)
                    self?.track()
                }
            }
        }
    }

    /// The label of the Space being closed with its close button.
    private var closing: Int?

    /// Where the others go when the Space with label `key` is closed: they stay
    /// centered. nil if there are so many that they are squeezed in.
    private func closedUp(_ bar: Bar, without key: Int) -> [BarItem]? {
        let left = bar.items.filter { $0.key != key }
        guard !left.isEmpty, left.count < bar.items.count, bar.items.allSatisfy(\.isThumbnail) else { return nil }
        let step = bar.items[1].rect.minX - bar.items[0].rect.minX, width = bar.items[0].rect.width
        func x(_ index: Int, of count: Int) -> CGFloat {
            (bar.area.width / 2 + (CGFloat(index) - CGFloat(count - 1) / 2) * step - width / 2).rounded()
        }
        guard zip(bar.items.indices, bar.items).allSatisfy({ abs($1.rect.minX - x($0, of: bar.items.count)) <= 1 }) else { return nil }
        return left.enumerated().map { $1.moved(to: x($0, of: left.count)) }
    }

    /// A Space was closed: the labels set off before we read where each thumbnail
    /// goes, as that takes a few frames. Mostly they are under way already.
    private func closeUp(began: CFTimeInterval) {
        guard let key = closing, isOpen, closingSince == nil, drag == nil,
              let bar = bars.first(where: { bar in bar.items.contains { $0.key == key } }),
              let left = closedUp(bar, without: key) else { return }
        closing = nil
        if let move = closingMove {
            move.go(began: began) // unless it has
            bar.overlay.adopt(left, began: began)
        } else {
            bar.overlay.moveBegan = began
            bar.overlay.show(left)
        }
        closingMove = nil
    }
    private var closingMove: PreparedMove?

    /// When a Space was last made while Mission Control was open.
    private var spaceMade: CFTimeInterval?

    /// A Space was made while Mission Control is open: probably a desktop added
    /// with its + button. Looks closely for its thumbnail, as that sets off fast
    /// and over a long way: noticed a little late, the label would trail it.
    private func watchForNewSpace(since time: CFTimeInterval) {
        spaceMade = time
        guard follower == nil, barWatch?.isDue != true, isOpen, closingSince == nil, CACurrentMediaTime() - time < 0.3 else { return }
        let changed = bars.contains { bar in
            bar.list.flatMap(Self.children).map { $0.count != bar.elements.count } ?? false
        }
        if changed {
            Self.log.notice("new Space's thumbnail after \(Int((CACurrentMediaTime() - time) * 1000), privacy: .public) ms")
            track()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in
                MainActor.assumeIsolated { self?.watchForNewSpace(since: time) }
            }
        }
    }

    private func handle(_ notification: String) {
        Self.log.notice("dock: \(notification, privacy: .public)")
        switch notification {
        case "AXExposeShowAllWindows":
            if isOpen, awaitsConfirmation { awaitsConfirmation = false } else { setOpen(true) }
        default: setOpen(false) // app windows, desktop or exit: not the Mission Control overview
        }
    }

    private func poll() {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let open = list.contains {
            ($0[kCGWindowOwnerName as String] as? String) == "Dock"
                && ($0[kCGWindowLayer as String] as? Int) == 18
        }
        if open != isOpen {
            Self.log.notice("dock window poll: open=\(open, privacy: .public)")
            setOpen(open)
        }
    }

    // MARK: Showing

    /// Supplies the Spaces of every display, in Mission Control order, with the
    /// name and style for each.
    var spacesForBars: () -> [(space: SpaceInfo, name: String, style: SpaceStyle?)] = { [] }

    /// Displays that were showing a fullscreen app until now, and its Space. (As
    /// Mission Control opens there, macOS soon reports a desktop instead.)
    var fullscreenDisplays: () -> [String: SkyLight.SpaceID] = { [:] }

    /// Called first thing when Mission Control opens from a fullscreen app, with
    /// the displays.
    var opensFromFullscreen: (Set<String>) -> Void = { _ in }

    private typealias Entry = (space: SpaceInfo, name: String, style: SpaceStyle?)

    /// A thumbnail we've seen: the Dock's element, our label's key, its Space.
    fileprivate struct Known {
        let element: AXUIElement
        let key: Int
        let space: SkyLight.SpaceID?
    }

    /// One display's Spaces bar and our overlay on it.
    @MainActor fileprivate final class Bar {
        let display: String
        let window: NSWindow
        let overlay: SpacesBarOverlay
        /// The display in global top-left (accessibility) coordinates.
        let area: CGRect
        var list: AXUIElement?
        var elements: [AXUIElement] = []
        var items: [BarItem] = []
        /// Item frames in global top-left coordinates, by index.
        var globalFrames: [Int: CGRect] = [:]
        var known: [Known] = []
        /// When its items were last looked at.
        var readAt: CFTimeInterval?
        /// The add button, where new thumbnails come from.
        var addButton: AXUIElement?
        /// Since when the bar and the window server list different Spaces.
        var disagreeSince: CFTimeInterval?
        /// The fullscreen Space Mission Control was opened from, if any.
        var fullscreenHome: SkyLight.SpaceID?
        /// Where each item's title sat in the collapsed bar, by key.
        var collapsedRects: [Int: CGRect] = [:]

        init(display: String, screen: NSScreen, primaryHeight: CGFloat) {
            self.display = display
            area = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                          width: screen.frame.width, height: screen.frame.height)
            overlay = SpacesBarOverlay(size: screen.frame.size)
            window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = .statusBar // above Mission Control (Dock layers 18–20)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.animationBehavior = .none // or macOS zooms the window in
            window.ignoresMouseEvents = true
            window.contentView = overlay
            window.setFrame(screen.frame, display: false)
            guard MissionControlTree.isInWindowManager else { return }
            let content = NSView(frame: overlay.frame)
            overlay.autoresizingMask = .minYMargin // stays at the top
            window.contentView = content
            content.addSubview(overlay)
            reach(MissionControlTree.barReach)
        }

        /// macOS 27: how far down the overlay's window goes. No further than
        /// needed: what is drawn in one as big as the display is often held back
        /// for half a second as thumbnails move. That was so in 4 of 10 openings
        /// after a pause, and in 1 of 25 with all of this: a low window that
        /// stays on the screen and has no animations in it.
        /// Why macOS does it isn't known.
        ///
        /// Not changed in use, unless the bar is taller: macOS stretches the names
        /// along for a quarter of a second. So the name of a thumbnail dragged
        /// further down than this isn't seen there.
        func reach(_ height: CGFloat) {
            let height = min(height, area.height)
            guard window.frame.height != height else { return }
            let top = window.frame.maxY
            window.setFrame(NSRect(x: window.frame.minX, y: top - height, width: window.frame.width, height: height), display: false)
        }

        /// Takes the window, emptied, off the screen. On 27 it stays: after a while
        /// off it, what is drawn next is held back (see reach).
        func leave() {
            guard !MissionControlTree.isInWindowManager else { return }
            window.alphaValue = 0
            window.orderOut(nil)
        }

        /// Puts the window above Mission Control, on a layer of its own. On macOS 27
        /// that also keeps it from hiding windows: a thumbnail leaves out those
        /// that lie within another window of their Space, however transparent.
        func orderFront() {
            window.orderFrontRegardless()
            if !SkyLight.moveToOverlaySpace(CGWindowID(window.windowNumber)) {
                MissionControlLabel.log.notice("overlay on spaces \(SkyLight.spaces(forWindows: [CGWindowID(self.window.windowNumber)]), privacy: .public)")
            }
        }

        /// Whether a Spaces bar is this display's: by the display it belongs to
        /// in Mission Control. Where it is says less: a collapsed one is just
        /// above its display, so maybe on another.
        func holds(_ frame: CGRect, of owner: CGDirectDisplayID?) -> Bool {
            if let owner, let id = Displays.id(of: display) { return owner == id }
            return area.contains(CGPoint(x: frame.midX, y: max(frame.midY, area.minY + 1)))
        }
    }

    /// Bars of the connected displays; made when Mission Control opens.
    private var bars: [Bar] = []
    private var trackTimer: Timer?

    /// Reuses a display's overlay unless its geometry changed.
    private func prepareBars() {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var displays: [String] = []
        for entry in spacesForBars() where !displays.contains(entry.space.displayUUID) { displays.append(entry.space.displayUUID) }
        let old = bars
        bars = displays.compactMap { display in
            guard let screen = screenForDisplay(display) else { return nil }
            let area = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                              width: screen.frame.width, height: screen.frame.height)
            return old.first { $0.display == display && $0.area == area }
                ?? Bar(display: display, screen: screen, primaryHeight: primaryHeight)
        }
        for bar in old where !bars.contains(where: { $0 === bar }) { bar.window.close() }
    }

    private func setOpen(_ open: Bool) {
        let wasOpen = isOpen
        isOpen = open
        awaitsConfirmation = false
        let since = openingSince
        openingSince = nil
        if open, !wasOpen { openedAt = CACurrentMediaTime() }
        if open != wasOpen, MissionControlTree.isInWindowManager {
            if open { trust.opened(at: openedAt) } else { trust.closed() }
            updatePolling()
        }
        if wasOpen && !open { didClose() }
        guard open else {
            hide()
            return
        }
        prepareBars()
        let fullscreen = fullscreenDisplays()
        if !fullscreen.isEmpty { opensFromFullscreen(Set(fullscreen.keys)) }
        highlight = nil
        endDrag(settle: false)
        buttonWasDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        pairs = [:]
        lost = [:]
        for bar in bars {
            forget(bar)
            bar.collapsedRects = [:]
            bar.overlay.clear()
            bar.fullscreenHome = fullscreen[bar.display]
            bar.overlay.opensAtOnce = bar.fullscreenHome != nil
            bar.overlay.openingSince = since
            bar.overlay.highlightsTitles = !expectsThumbnails
            bar.window.alphaValue = 1
            bar.orderFront()
        }
        follower?.start(covered: bars.compactMap(cover))
        closingSince = nil
        namesStay = false
        readSpaces()
        thumbnailsChangedAt = CACurrentMediaTime()
        trackedAt = 0
        generation += 1
        barSeen = CACurrentMediaTime()
        escWasDown = CGEventSource.keyState(.combinedSessionState, key: 53)
        mouseUps = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseUp)
        mouseWasAt = nil
        lastDown = nil
        pressOutcome = nil
        trackTimer?.invalidate()
        watchPresses()
        // 60 Hz: our zoom has to start in the same frame or two as the bar's.
        trackTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        track()
        if since != nil, follower == nil { for bar in bars where bar.fullscreenHome != nil { uncover(bar) } }
        didOpen()
    }

    private func forget(_ bar: Bar) {
        bar.list = nil
        bar.elements = []
        bar.items = []
        bar.globalFrames = [:]
        bar.known = []
        bar.readAt = nil
        bar.disagreeSince = nil
    }

    private func hide() {
        endDrag(settle: false)
        trackTimer?.invalidate()
        trackTimer = nil
        stopWatchingPresses()
        barWatch?.stop()
        barWatch = nil
        if let follower {
            unnameHomes()
            follower.stop()
            pairs = [:]
            expectsThumbnails = false
        }
        highlight = nil
        bars.forEach(forget)
        // Let an exit that is still running finish.
        let left = namesStay || follower != nil ? 0 : closingSince.map { SpacesBarOverlay.animationDuration - (CACurrentMediaTime() - $0) } ?? 0
        namesStay = false
        closingSince = nil
        let generation = self.generation
        let remove = { [weak self] in
            guard let self, self.generation == generation else { return } // opened again
            for bar in self.bars {
                bar.overlay.clear()
                bar.leave()
            }
            Self.log.notice("hidden")
        }
        if left > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + left) { MainActor.assumeIsolated { remove() } }
        } else {
            remove()
        }
    }

    // MARK: Following the thumbnails (macOS 27)

    /// The item each thumbnail window shows, by key.
    private var pairs: [CGWindowID: Int] = [:]
    /// Items whose window went away, and when.
    private var lost: [Int: CFTimeInterval] = [:]

    private func thumbnailsChanged() {
        thumbnailsChangedAt = CACurrentMediaTime()
        trackedAt = 0
        if isOpen { track() }
    }

    /// Hands the follower the highlight's layer for every thumbnail.
    private func pairThumbnails() {
        guard let follower else { return }
        let windows = follower.current, now = CACurrentMediaTime()
        let there = Set(windows.map(\.id))
        for (id, key) in pairs where !there.contains(id) {
            pairs[id] = nil
            lost[key] = now
        }
        // By then the bar has noticed as well.
        lost = lost.filter { now - $0.value < 0.3 }
        let keys = Set(bars.flatMap(\.items).filter(\.isThumbnail).map(\.key))
        pairs = pairs.filter { keys.contains($0.value) }
        for bar in bars {
            let items = bar.items.filter(\.isThumbnail).map {
                ThumbnailPairing.Item(key: $0.key, rect: $0.rect.offsetBy(dx: bar.area.minX, dy: bar.area.minY))
            }
            pairs = ThumbnailPairing.pair(ThumbnailPairing.windows(windows, in: bar.area), with: items, known: pairs, gone: Set(lost.keys))
        }
        var labels: [CGWindowID: ThumbnailFollower.Label] = [:]
        for (id, key) in pairs {
            for bar in bars {
                if let layer = bar.overlay.label(key), bar.items.contains(where: { $0.key == key }) {
                    labels[id] = .init(layer: layer, area: bar.area)
                }
            }
        }
        follower.setLabels(labels)
    }

    /// The fullscreen Spaces whose name is, or will be, shown on themselves.
    private var namedHomes: Set<SkyLight.SpaceID> = []

    /// The fullscreen Space that Mission Control was opened from soon looks like a
    /// thumbnail, but for a while is still the Space itself (measured on macOS
    /// 27.3.1: 0.64 s from the start). The name is shown on it until then.
    private func cover(_ bar: Bar) -> ThumbnailFollower.Cover? {
        guard let home = bar.fullscreenHome else { return nil }
        namedHomes.insert(home)
        let count = generation + 1 // as it will be
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            MainActor.assumeIsolated { if self?.generation == count { self?.unnameHomes() } }
        }
        return .init(area: bar.area, onShrunk: revealsName(home))
    }

    /// Before that Space grows again, or the name would with it.
    private func unnameHomes() {
        guard !namedHomes.isEmpty else { return }
        follower?.uncover()
        namedHomes.forEach(hideName)
        namedHomes = []
    }

    /// Follows every bar's items (they move as the bar animates and expands on
    /// hover) and lays our names over them.
    ///
    /// Accessibility reports end states only: frames jump to thumbnail size as
    /// the bar starts to expand, which starts our zoom in. Closing is harder:
    /// - toggled (its key, its app): the items disappear as it starts;
    /// - a Space or window picked, or Esc: nothing changes until the exit
    ///   notification, when the animation is over. So the action itself (our
    ///   own switch, a click, Esc) starts ours.
    private func track() {
        guard isOpen else { return }
        if closedUnannounced() {
            Self.log.notice("Spaces bar gone: closed")
            setOpen(false)
            return
        }
        watchForDrag()
        if follower == nil { watchForClose() } else { watchForEsc() }
        if let since = closingSince {
            // Still open well after: it wasn't closing after all, show them again.
            guard CACurrentMediaTime() - since > 0.6 else { return }
            closingSince = nil
            namesStay = false
            bars.forEach { $0.list = nil; $0.overlay.uncut() }
        }
        guard follower == nil || isTrackingDue() else { return }
        // Asked while it handles a click, the Dock would keep us waiting.
        if barWatch?.isDue == true { return }
        if bars.contains(where: { $0.list == nil }) { findLists() }
        // Spaces can be added, removed and reordered while we're open.
        // On 27 that changes the thumbnails too: rarely enough without.
        let now = CACurrentMediaTime()
        if now - spacesRead > (follower == nil || now - thumbnailsChangedAt < 1 ? 0.25 : 1) { readSpaces() }
        for bar in bars {
            track(bar)
            if closingSince != nil { return } // found out just now
        }
        pairThumbnails()
        finishDrop()
    }

    /// When thumbnails last came or went, and the bars were last read (macOS 27).
    private var thumbnailsChangedAt: CFTimeInterval = 0
    private var trackedAt: CFTimeInterval = 0

    /// On macOS 27 the labels follow the thumbnails by themselves, and those are
    /// new windows whenever the bar changes. So the bars, which take a few dozen
    /// requests to read, need a close look only just after that.
    private func isTrackingDue() -> Bool {
        let now = CACurrentMediaTime()
        guard now - trackedAt > (now - thumbnailsChangedAt < 0.5 ? 0.03 : 0.2) else { return false }
        trackedAt = now
        return true
    }

    private var spaces: [(space: SpaceInfo, name: String, style: SpaceStyle?)] = []
    private var spacesRead: CFTimeInterval = 0

    private func readSpaces() {
        let order = spaces.map(\.space.id), before = Set(order)
        spaces = spacesForBars()
        spacesRead = CACurrentMediaTime()
        // On macOS 27 names are in the thumbnails, and "Desktop 2" may be another now.
        let isReordered = follower != nil && order != spaces.map(\.space.id)
        guard isOpen, !before.isEmpty, isReordered || before != Set(spaces.map(\.space.id)) else { return }
        // Not now: the labels in the bar have to set off first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated { self?.spacesChanged() }
        }
    }

    private func spaces(of bar: Bar) -> [(space: SpaceInfo, name: String, style: SpaceStyle?)] {
        spaces.filter { $0.space.displayUUID == bar.display }
    }

    private func track(_ bar: Bar, again: Bool = false) {
        guard var list = bar.list else { return }
        let looked = CACurrentMediaTime()
        var children = Self.children(list) ?? []
        if children.isEmpty {
            // Closing, or the bar was only rebuilt (a Space added or removed)?
            bar.list = nil
            findLists()
            children = bar.list.flatMap(Self.children) ?? []
            guard let rebuilt = bar.list, !children.isEmpty else {
                bar.list = nil
                if !bar.items.isEmpty { leave("items gone") }
                return
            }
            list = rebuilt
        }
        if children.count == bar.items.count - 1, closing != nil, let began = barWatch?.change(in: list, waitingUpTo: 0.004) {
            closeUp(began: began) // first thing: finding out the rest takes a while
        }
        // Asked once for all of them on macOS 27. If it doesn't answer just now,
        // they stay as they are until the next look.
        let listFrame = MissionControlTree.isInWindowManager ? Self.frame(list) : nil
        if MissionControlTree.isInWindowManager, listFrame == nil { return }
        guard let entries = match(children, in: bar) else { return }
        let elements = children
        bar.elements = elements
        if bar.globalFrames.count > elements.count { bar.globalFrames = [:] }
        bar.overlay.sinceLastRead = bar.readAt.map { CACurrentMediaTime() - $0 }
        bar.readAt = CACurrentMediaTime()
        bar.overlay.lookedAt = looked
        // The thumbnails go fast and far when a Space is added or closed: every
        // few milliseconds count.
        bar.overlay.moveBegan = nil
        if elements.count != bar.items.count {
            if let began = barWatch?.change(in: list, waitingUpTo: 0.004) {
                bar.overlay.moveBegan = began
            } else if elements.count > bar.items.count, let made = spaceMade, looked - made < 0.4 {
                bar.overlay.moveBegan = made
            }
        }
        var out: [BarItem] = []
        for (index, (element, entry)) in zip(elements, entries).enumerated() {
            guard var frame = Self.frame(element), let whole = listFrame ?? Self.frame(list) else {
                // Not answering just now: leave it where it was.
                if let old = bar.items.first(where: { $0.key == entry.key }) { out.append(old) }
                continue
            }
            // macOS 26 reports the collapsed titles one bar-height above where
            // they are drawn (32 pt above the display for a 40 pt bar): shift
            // them into the bar.
            if MissionControlTree.isInWindowManager {
                frame = MissionControlTree.thumbnailFrame(frame, in: whole)
            } else if frame.minY < bar.area.minY {
                frame.origin.y += whole.height
            }
            bar.globalFrames[index] = frame
            // The name and the highlight go by the picture, the pointer by all of it.
            if MissionControlTree.isInWindowManager, frame.height > BarItem.collapsedHeight { frame = MissionControlTree.picture(in: frame) }
            let rect = frame.offsetBy(dx: -bar.area.minX, dy: -bar.area.minY)
            if rect.height <= BarItem.collapsedHeight { bar.collapsedRects[entry.key] = rect }
            let space = entry.space
            out.append(BarItem(key: entry.key, id: space?.space.id ?? 0, index: index, rect: rect,
                               collapsedRect: bar.collapsedRects[entry.key],
                               name: space?.name ?? Self.string(element, kAXTitleAttribute) ?? "", style: space?.style,
                               isCurrent: space?.space.isCurrent ?? false, isDesktop: space.map { $0.space.kind == .desktop } ?? true))
        }
        if let lastDragged, let index = BarItem.correct(&out, key: lastDragged) {
            bar.globalFrames[out[index].index] = out[index].rect.offsetBy(dx: bar.area.minX, dy: bar.area.minY)
        }
        if out != bar.items {
            let moved = out.map(\.rect) != bar.items.map(\.rect)
            // Read just as a Space is added or closed, the others may have moved
            // already and the list not changed yet. It's one motion: look again.
            if moved, !again, elements.count == bar.items.count, barWatch?.change(in: list, waitingUpTo: 0.006) != nil {
                track(bar, again: true)
                return
            }
            if moved, again, elements.count == bar.items.count { return } // next time
            let old = bar.items
            bar.items = out
            if MissionControlTree.isInWindowManager, let end = out.map(\.rect.maxY).max() {
                bar.reach(max(end + 60, bar.window.frame.height))
            }
            let add = addButtonFrame(bar)
            let clicked = (lastDown ?? CGEvent(source: nil)?.location).flatMap { point in add?.insetBy(dx: -20, dy: -20).contains(point) } ?? false
            bar.overlay.newSpaceX = clicked ? add.map { $0.midX - bar.area.minX } : nil
            let start = CACurrentMediaTime()
            if follower != nil { keepHighlight(on: bar, before: old) }
            bar.overlay.show(out)
            if moved {
                Self.log.notice("bar \(bar.display.prefix(4), privacy: .public): \(out.map { "\($0.name)@\(Int($0.rect.minX)),\(Int($0.rect.minY)) \(Int($0.rect.width))x\(Int($0.rect.height))" }.joined(separator: "; "), privacy: .public) (drawn in \(Int((CACurrentMediaTime() - start) * 1000), privacy: .public) ms)")
            }
        }
    }

    /// Tells which Space each thumbnail is.
    ///
    /// The bar and the window server list Spaces in the same order, but don't
    /// change at the same moment when a Space is added, removed or dragged
    /// elsewhere. So each thumbnail, once known, keeps its Space while the two
    /// lists disagree, and labels can move along at once. nil: can't tell yet.
    private func match(_ elements: [AXUIElement], in bar: Bar) -> [(key: Int, space: Entry?)]? {
        let now = CACurrentMediaTime()
        var known = elements.map { element in bar.known.first { CFEqual($0.element, element) } }
        // A dragged thumbnail leaves the bar when pulled out of it and comes
        // back as a new one: it keeps its Space and its label.
        if let item = drag?.item ?? pendingDrop?.item, let index = known.firstIndex(where: { $0 == nil }),
           known.contains(where: { $0 != nil }), !known.contains(where: { $0?.key == item.key }) {
            known[index] = Known(element: elements[index], key: item.key, space: item.id)
        }
        var live = spaces(of: bar)
        // Every thumbnail already known still sits where its Space is listed.
        func agree() -> Bool {
            live.count == elements.count && zip(known, live).allSatisfy { $0?.space == nil || $0?.space == $1.space.id }
        }
        if !agree() || known.contains(where: { $0?.space == nil }) {
            readSpaces()
            live = spaces(of: bar)
        }
        var ids: [SkyLight.SpaceID?]
        if agree() {
            bar.disagreeSince = nil
            ids = live.map(\.space.id)
        } else {
            let since = bar.disagreeSince ?? now
            bar.disagreeSince = since
            if drag == nil, now - since > 1, live.count == elements.count {
                ids = live.map(\.space.id) // the window server has the last word
            } else if known.contains(where: { $0 != nil }) {
                ids = known.map { $0?.space }
            } else {
                return nil
            }
        }
        var next: [Known] = []
        for (element, (old, id)) in zip(elements, zip(known, ids)) {
            // A rebuilt thumbnail takes over the label of the one it replaces.
            let replaced = old != nil || id == nil ? nil : bar.known.first { k in
                k.space == id && !elements.contains { CFEqual($0, k.element) } && !next.contains { $0.key == k.key }
            }
            var key = old?.key ?? replaced?.key
            if key == nil { nextKey += 1; key = nextKey }
            next.append(Known(element: element, key: key!, space: id))
        }
        if bar.known.count != next.count || !zip(bar.known, next).allSatisfy({ $0.key == $1.key && $0.space == $1.space }) {
            Self.log.notice("match \(bar.display.prefix(4), privacy: .public): \(known.filter { $0 != nil }.count, privacy: .public) of \(elements.count, privacy: .public) known, window server lists \(live.count, privacy: .public), agree: \(bar.disagreeSince == nil, privacy: .public)")
        }
        bar.known = next
        return next.map { item in (item.key, live.first { $0.space.id == item.space } ?? spaces.first { $0.space.id == item.space }) }
    }
    private var nextKey = 0

    /// Mission Control started closing. Cancelled, or staying on the current
    /// Space: the names slide up off the screen with the bar. Going to another
    /// Space (`target`): it grows out of its thumbnail, in front of the bar,
    /// which stays where it is; so do the names.
    private func leave(_ reason: String, to target: Target? = nil) {
        guard follower == nil, closingSince == nil else { return }
        closingSince = CACurrentMediaTime()
        endDrag(settle: false)
        let chosen = target.flatMap { t in t.bar.items.first { $0.index == t.index && $0.isThumbnail && !$0.isCurrent } }
        for bar in bars {
            let home = bar.items.first { $0.id == bar.fullscreenHome && $0.isThumbnail }
            bar.globalFrames = [:]
            bar.items = []
            if let target, let chosen, target.bar === bar {
                cover(bar, from: chosen.rect)
            } else if chosen == nil, let home {
                cover(bar, from: home.rect, orSlide: true)
            } else {
                bar.overlay.slideOut()
            }
        }
        Self.log.notice("closing (\(reason, privacy: .public)): names \(chosen != nil ? "stay" : "slide up", privacy: .public)")
    }

    private var coverTimer: Timer?
    /// The names stay until Mission Control is gone, behind the chosen Space.
    private var namesStay = false

    /// Our overlay is in front of everything, the growing Space included. So
    /// what that Space covers is cut out of the names, from the moment it sets
    /// off and in step with it.
    ///
    /// `orSlide`: it may also be that nothing grows and the bar slides up.
    private func cover(_ bar: Bar, from thumbnail: CGRect, orSlide: Bool = false) {
        namesStay = true
        let started = CACurrentMediaTime()
        coverTimer?.invalidate()
        coverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 240, repeats: true) { [weak self, weak bar] timer in
            MainActor.assumeIsolated {
                guard let self, let bar, self.namesStay, CACurrentMediaTime() - started < 0.6 else { timer.invalidate(); return }
                guard let width = self.zoomingSpaceWidth(on: bar, thumbnail: thumbnail) else {
                    let waited = CACurrentMediaTime() - started
                    if orSlide, waited > 0.06 {
                        timer.invalidate()
                        self.namesStay = false
                        bar.overlay.slideOut(lead: waited - 0.02)
                    }
                    return
                }
                let progress = (width - thumbnail.width) / max(bar.area.width - thumbnail.width, 1)
                bar.overlay.cut(thumbnail)
                // The very first steps are too small to tell the time from.
                guard progress > 0.02 else { return }
                timer.invalidate()
                bar.overlay.growCut(from: thumbnail, progress: progress)
            }
        }
    }

    /// Opened from a fullscreen app, the other way round: that Space shrinks
    /// into its thumbnail, in front of the bar, and uncovers the names.
    private func uncover(_ bar: Bar) {
        bar.overlay.cut(bar.overlay.bounds)
        let generation = self.generation, started = CACurrentMediaTime()
        coverTimer?.invalidate()
        coverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 240, repeats: true) { [weak self, weak bar] timer in
            MainActor.assumeIsolated {
                guard let self, let bar, self.generation == generation, self.isOpen, self.closingSince == nil,
                      CACurrentMediaTime() - started < 0.4 else {
                    timer.invalidate()
                    if self?.generation == generation { bar?.overlay.uncut() }
                    return
                }
                guard let thumbnail = bar.items.first(where: { $0.id == bar.fullscreenHome && $0.isThumbnail })?.rect,
                      let width = self.zoomingSpaceWidth(on: bar, thumbnail: thumbnail) else { return }
                let left = (width - thumbnail.width) / max(bar.area.width - thumbnail.width, 1)
                guard left < 0.98 else { return }
                timer.invalidate()
                bar.overlay.shrinkCut(to: thumbnail, progress: 1 - left)
            }
        }
    }

    /// Width of the Space growing out of `thumbnail`, or shrinking into it: the
    /// Dock's wallpaper window for it, which only then is on screen at that size.
    private func zoomingSpaceWidth(on bar: Bar, thumbnail: CGRect) -> CGFloat? {
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        let center = CGPoint(x: thumbnail.midX + bar.area.minX, y: thumbnail.midY + bar.area.minY)
        for info in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard let owner = info[kCGWindowOwnerName as String] as? String, MissionControlTree.wallpaperOwners.contains(owner),
                  let layer = info[kCGWindowLayer as String] as? Int, layer < desktop,
                  let bounds = info[kCGWindowBounds as String],
                  let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary),
                  rect.width >= thumbnail.width - 1, rect.width < bar.area.width - 1, rect.contains(center) else { continue }
            return rect.width
        }
        return nil
    }

    private var escWasDown = false
    private var mouseUps: UInt32 = 0
    private var mouseWasAt: CGPoint?
    /// Where the button last went down, if the tap saw it.
    private var lastDown: CGPoint?

    /// Esc, or a click on a thumbnail or anywhere below the bar, closes
    /// Mission Control. Polled: it keeps key events from other apps' monitors.
    private func watchForClose() {
        let esc = CGEventSource.keyState(.combinedSessionState, key: 53)
        if esc && !escWasDown { leave("esc") }
        escWasDown = esc

        let ups = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseUp)
        let point = CGEvent(source: nil)?.location
        // Where the button went down, to tell a click from dragging a window.
        if !CGEventSource.buttonState(.combinedSessionState, button: .left) || mouseWasAt == nil {
            defer { mouseWasAt = point; mouseUps = ups }
            guard ups != mouseUps, !pressWasDrag, let point, let start = lastDown ?? mouseWasAt,
                  hypot(point.x - start.x, point.y - start.y) < 6 else { return }
            // As it was when the button went down: by now the click may have
            // closed a Space, and other thumbnails be under the pointer.
            let outcome = pressOutcome ?? self.outcome(ofClickAt: point)
            pressOutcome = nil
            if outcome.closes { leave("click", to: outcome.target) }
        }
    }

    /// macOS 27: Mission Control is about to close, and the highlight would hang
    /// where its thumbnail was.
    private func vanish(_ reason: String) {
        guard let follower, isOpen, !isDragging else { return }
        Self.log.notice("closing (\(reason, privacy: .public))")
        vanishedAt = CACurrentMediaTime()
        unnameHomes()
        follower.isHighlighting = false
        let generation = self.generation
        // Still open well after: it wasn't closing after all.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, self.generation == generation else { return }
                follower.isHighlighting = self.highlight != nil
            }
        }
    }

    private func watchForEsc() {
        let esc = CGEventSource.keyState(.combinedSessionState, key: 53)
        if esc && !escWasDown { vanish("esc") }
        escWasDown = esc
    }

    /// Before Mission Control gets to see it. (See watchForClose.)
    private func released(at point: CGPoint) {
        defer { pressOutcome = nil }
        guard !pressWasDrag, let start = lastDown, hypot(point.x - start.x, point.y - start.y) < 6,
              pressOutcome?.closes == true else { return }
        vanish("click")
    }

    // MARK: Dragging

    /// A thumbnail being dragged to another place in the bar.
    private struct Drag {
        let bar: Bar
        let item: BarItem
        var start: CGPoint // where it was grabbed (global, top-left)
    }
    private var drag: Drag?
    /// Stays after the drop: the Dock may still be wrong about its place.
    private var lastDragged: Int?
    private var dragTimer: Timer?
    private var buttonWasDown = false
    /// Where the button went down, and the thumbnail there.
    private var press: (point: CGPoint, bar: Bar?, item: BarItem?)?
    /// Something (a thumbnail or a window) is being dragged: no highlight.
    private var isDragging = false
    /// The last press turned into a drag, so letting go is no click.
    private var pressWasDrag = false

    private func watchForDrag() {
        let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
        defer { buttonWasDown = down }
        guard let point = CGEvent(source: nil)?.location else { return }
        if down && !buttonWasDown {
            pressed(at: point)
        } else if !down {
            press = nil
            if isDragging { endDrag(settle: true) }
        }
        guard down, !isDragging, let press, hypot(point.x - press.point.x, point.y - press.point.y) > 3 else { return }
        isDragging = true
        pressWasDrag = true
        barWatch?.stop() // and leave the Dock alone
        pendingDrop = nil
        highlight = nil
        // Accessibility only tells which slot a dragged thumbnail would get, so
        // its label follows the pointer, like the thumbnail itself. Fullscreen
        // apps have no label there, but have to be recognized when they are
        // pulled out of the bar and come back (see match).
        // A display's only thumbnail can't be moved at all.
        guard let bar = press.bar, let item = press.item, item.isThumbnail, bar.items.count > 1 else { return }
        drag = Drag(bar: bar, item: item, start: press.point)
        lastDragged = item.key
        Self.log.notice("drag: \(item.name, privacy: .public)")
        guard follower == nil else { return } // follows the thumbnail itself
        bars.forEach { $0.overlay.setLifted(item.key) }
        moveDragged()
        dragTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.moveDragged() }
        }
    }

    private func pressed(at point: CGPoint) {
        pickedUp = nil
        pressWasDrag = false
        let target = item(at: point)
        press = (point, target?.bar, target.flatMap { t in t.bar.items.first { $0.index == t.index } })
        pressOutcome = outcome(ofClickAt: point)
    }

    /// The press itself. Looking at the button now and then finds it late: with
    /// the pointer already moving, the grabbed point would be off, and the label
    /// off its thumbnail's middle for the whole drag.
    private var pressTap: CFMachPort?
    /// Where the pointer was when the Dock picked the thumbnail up: it only does
    /// after a few points, and the thumbnail stays that far behind from then on.
    private var pickedUp: CGPoint?
    /// Measured on macOS 26: at the first movement of more than 5 pt, sideways
    /// or up and down.
    private static func picksUp(_ start: CGPoint, _ point: CGPoint) -> Bool {
        max(abs(point.x - start.x), abs(point.y - start.y)) > 5
    }
    private var pressSource: CFRunLoopSource?

    private func watchPresses() {
        guard pressTap == nil else { return }
        // Only listens: a busy moment here must not hold up clicks.
        var events = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
        if follower != nil { events |= CGEventMask(1 << CGEventType.leftMouseUp.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: events,
                                          callback: { _, type, event, refcon in
            if let refcon {
                let me = Unmanaged<MissionControlLabel>.fromOpaque(refcon).takeUnretainedValue()
                MainActor.assumeIsolated { me.handlePress(type, at: event.location) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Self.log.error("press tap unavailable")
            return
        }
        pressTap = tap
        pressSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), pressSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopWatchingPresses() {
        if let pressTap { CFMachPortInvalidate(pressTap) }
        if let pressSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), pressSource, .commonModes) }
        pressTap = nil
        pressSource = nil
    }

    private func handlePress(_ type: CGEventType, at point: CGPoint) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let pressTap { CGEvent.tapEnable(tap: pressTap, enable: true) }
            return
        }
        guard isOpen else { return }
        if type == .leftMouseDragged {
            if pickedUp == nil, let press, Self.picksUp(press.point, point) { pickedUp = point }
            // Right away, like the Dock: on the next tick of a timer the label
            // would be a frame behind its thumbnail.
            if !isDragging { watchForDrag() }
            if drag != nil {
                moveDragged(to: point)
                CATransaction.flush()
            }
            return
        }
        if type == .leftMouseUp { released(at: point) }
        guard type == .leftMouseDown else { return }
        lastDown = point
        if isDragging { // the drag was noticed before this arrived
            drag?.start = point
        } else {
            pressed(at: point)
            buttonWasDown = true
            watchBar(pressedAt: point)
        }
    }

    /// Places the label by the Dock's own rule for the dragged thumbnail (macOS
    /// 26, read from its code and measured from three grab points).
    ///
    /// - The thumbnail follows the pointer from where it was picked up (see
    ///   pickedUp), its corner on whole points.
    /// - While the pointer is inside a bar it only moves sideways, and stops at
    ///   the ends of that bar. The current desktop, and one with nowhere else to
    ///   go, never leaves its own bar, wherever the pointer is.
    /// - Outside it moves freely. Vertically the Dock has it mirrored: grabbed
    ///   above its middle, a thumbnail hangs higher, not lower, plus a distance
    ///   that depends on the display it comes from.
    /// - Over another display it takes the size of the thumbnails there. The
    ///   name on it keeps its size.
    ///
    /// Drawn on every display: thumbnails can be dragged to another one.
    /// `point`: the pointer, from the event that moved it if there is one.
    private func moveDragged(to point: CGPoint? = nil) {
        guard follower == nil, let drag, let point = point ?? CGEvent(source: nil)?.location else { return }
        let home = drag.bar.area, rect = drag.item.rect
        if pressTap == nil, pickedUp == nil, Self.picksUp(drag.start, point) { pickedUp = point }
        /// Any other thumbnail in the bar, for size and height.
        func slot(in bar: Bar) -> CGRect? { bar.items.first { $0.isThumbnail && $0.key != drag.item.key }?.rect }
        let staysInBar = drag.item.isDesktop
            && (drag.item.isCurrent || bars.count < 2 || drag.bar.items.filter(\.isDesktop).count < 2)
        let inside = staysInBar ? drag.bar : bars.first { bar in
            guard bar.area.contains(point), let slot = slot(in: bar) else { return false }
            return point.y - bar.area.minY < slot.maxY + BarItem.gapBelow
        }
        let under = staysInBar ? drag.bar : bars.first { $0.area.contains(point) }
        let size = under.flatMap(slot)?.size ?? rect.size
        let moved = pickedUp.map { point.x - $0.x } ?? 0
        let center = BarItem.draggedCenter(
            rect.offsetBy(dx: home.minX, dy: home.minY), moved: moved,
            y: inside.map { $0.area.minY + (slot(in: $0) ?? rect).midY }
                ?? point.y + (drag.start.y - home.minY - rect.midY) + BarItem.dragDrop(rect),
            within: inside.map { $0.area.minX...$0.area.maxX })
        for bar in bars {
            bar.overlay.moveLifted(drag.item, to: CGPoint(x: center.x - bar.area.minX, y: center.y - bar.area.minY), thumbnail: size)
        }
    }

    /// `settle`: dropped, the label glides to its thumbnail's place.
    private func endDrag(settle: Bool) {
        dragTimer?.invalidate()
        dragTimer = nil
        isDragging = false
        press = nil
        if !settle {
            pendingDrop = nil
            bars.forEach { $0.overlay.clearLifted() }
        }
        guard let drag else { return }
        self.drag = nil
        for bar in bars { bar.disagreeSince = nil } // gives the window server time to follow
        if settle {
            pendingDrop = (drag.item, CACurrentMediaTime())
            finishDrop()
        }
        Self.log.notice("drag: dropped")
    }

    /// A dropped thumbnail may take a moment to be back in a bar. Until then
    /// its label waits where it was dropped.
    private var pendingDrop: (item: BarItem, since: CFTimeInterval)?

    private func finishDrop() {
        guard let pending = pendingDrop else { return }
        if follower != nil {
            let isBack = bars.contains { $0.items.contains { $0.key == pending.item.key } }
            if isBack || CACurrentMediaTime() - pending.since > 1 { pendingDrop = nil }
            return
        }
        if let home = bars.first(where: { $0.overlay.settleLifted(pending.item.key) }) {
            for bar in bars where bar !== home { bar.overlay.clearLifted() }
        } else if CACurrentMediaTime() - pending.since > 1 {
            bars.forEach { $0.overlay.clearLifted() }
        } else {
            return
        }
        pendingDrop = nil
    }

    /// What the click now going on does, from when the button went down.
    private var pressOutcome: (closes: Bool, target: Target?)?

    /// Whether a click closes Mission Control, and the thumbnail it's on. Goes
    /// by where the thumbnails are seen: they may still be on the move.
    private func outcome(ofClickAt point: CGPoint) -> (closes: Bool, target: Target?) {
        var seen: (target: Target, frame: CGRect)?
        for bar in bars where seen == nil && bar.area.contains(point) {
            if let (index, rect) = bar.overlay.item(at: CGPoint(x: point.x - bar.area.minX, y: point.y - bar.area.minY)) {
                seen = (Target(bar: bar, index: index), rect.offsetBy(dx: bar.area.minX, dy: bar.area.minY))
            }
        }
        return (closesMissionControl(clickAt: point, on: seen?.target, frame: seen?.frame), seen?.target)
    }

    private func closesMissionControl(clickAt point: CGPoint, on target: Target?, frame: CGRect?) -> Bool {
        if let target, let frame {
            // ⌥-clicked, Mission Control goes to that desktop (if it isn't the
            // current one) but stays open.
            if CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate),
               let item = target.bar.items.first(where: { $0.index == target.index }), item.isDesktop { return false }
            // Its top-left corner holds the button that removes the Space.
            return !(point.x < frame.minX + 22 && point.y < frame.minY + 22)
        }
        guard let bar = bars.first(where: { $0.area.contains(point) }),
              let bottom = bar.globalFrames.values.map(\.maxY).max() else { return false }
        return point.y > bottom + 30 // below the bar and its titles
    }

    private var closingSince: CFTimeInterval?
    /// Counts openings, so a late removal can't hide the next one.
    private var generation = 0

    private var workingBar: Bar? {
        let display = workingDisplay()
        return bars.first { $0.display == display } ?? bars.first
    }

    /// Whether a Spaces bar (global, top-left frame) is on the display you're
    /// working on. `owner`: its display, if known.
    func isOnWorkingDisplay(_ owner: CGDirectDisplayID?, _ frame: CGRect) -> Bool {
        guard NSScreen.screens.count > 1, let bar = workingBar else { return true }
        return bar.holds(frame, of: owner)
    }

    /// Finds each display's bar in the Dock's accessibility tree.
    private func hasSpacesBar() -> Bool {
        guard let root = MissionControlTree.root else { return false }
        func search(_ element: AXUIElement, _ depth: Int) -> Bool {
            if Self.string(element, kAXIdentifierAttribute) == "mc.spaces.list" { return true }
            // The bar comes after all the windows.
            return depth < 6 && (Self.children(element) ?? []).reversed().contains { search($0, depth + 1) }
        }
        return search(root, 0)
    }

    private func findLists() {
        guard let root = MissionControlTree.root else { return }
        var queue: [(AXUIElement, Int, CGDirectDisplayID?)] = [(root, 0, nil)]
        while !queue.isEmpty {
            let (element, depth, above) = queue.removeFirst()
            let display = above ?? Displays.id(ofMissionControlPart: element)
            if Self.string(element, kAXIdentifierAttribute) == "mc.spaces.list" {
                if let frame = Self.frame(element), let bar = bars.first(where: { $0.holds(frame, of: display) }) {
                    bar.list = element
                    let siblings = Self.attr(element, kAXParentAttribute).flatMap { Self.children($0 as! AXUIElement) } ?? []
                    bar.addButton = siblings.first { Self.string($0, kAXIdentifierAttribute) == "mc.spaces.add" }
                }
                continue
            }
            if depth < 6, let kids = Self.children(element) { queue += kids.map { ($0, depth + 1, display) } }
        }
    }

    private static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func string(_ e: AXUIElement, _ name: String) -> String? { attr(e, name) as? String }
    private static func children(_ e: AXUIElement) -> [AXUIElement]? { attr(e, kAXChildrenAttribute) as? [AXUIElement] }
    /// Where the + button is seen. macOS 27 reports a place off the screen, but
    /// draws it at the right end of the bar, its middle 30 pt from the edge.
    private func addButtonFrame(_ bar: Bar) -> CGRect? {
        guard let button = bar.addButton else { return nil }
        guard MissionControlTree.isInWindowManager else { return Self.frame(button) }
        guard let whole = bar.list.flatMap(Self.frame) else { return nil }
        return CGRect(x: bar.area.maxX - 50, y: whole.minY + 20, width: 40, height: max(whole.height - 40, 0))
    }
    private static func frame(_ e: AXUIElement) -> CGRect? {
        // Both in one request: half the round trips to the Dock.
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, .stopOnError, &values) == .success,
              let pair = values as? [AnyObject], pair.count == 2,
              pair.allSatisfy({ CFGetTypeID($0) == AXValueGetTypeID() }) else { return nil }
        let p = pair[0], z = pair[1]
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(z as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    /// A thumbnail (or collapsed title) in one of the bars.
    @MainActor struct Target {
        fileprivate let bar: Bar
        let index: Int
        fileprivate var frame: CGRect? { bar.globalFrames[index] }
    }

    /// Space highlighted by the shortcut or the pointer, if any.
    private var highlight: Target? {
        didSet {
            for bar in bars { bar.overlay.setHighlight(highlight?.bar === bar ? highlight?.index : nil) }
            follower?.isHighlighting = highlight != nil
        }
    }

    /// Items came, went or changed places: the highlight stays with its own.
    private func keepHighlight(on bar: Bar, before old: [BarItem]) {
        guard let highlight, highlight.bar === bar, let key = old.first(where: { $0.index == highlight.index })?.key else { return }
        let index = bar.items.first { $0.key == key }?.index
        if index != highlight.index { self.highlight = index.map { Target(bar: bar, index: $0) } }
    }

    /// The pointer moved to `point` (global, top-left): highlight the
    /// thumbnail under it, as ⌘Tab does.
    @discardableResult
    func hover(at point: CGPoint) -> Bool {
        guard !isDragging, let target = item(at: point),
              target.bar !== highlight?.bar || target.index != highlight?.index else { return false }
        highlight = target
        return true
    }

    /// The thumbnail under a global (top-left) point.
    func item(at point: CGPoint) -> Target? {
        guard isOpen else { return nil }
        for bar in bars {
            if let index = bar.globalFrames.first(where: { $0.value.contains(point) })?.key { return Target(bar: bar, index: index) }
        }
        return nil
    }

    /// Moves the highlight along its Spaces bar (wrapping), starting on the
    /// display you're working on.
    func stepHighlight(_ delta: Int) {
        guard isOpen, !isDragging, let bar = highlight?.bar ?? workingBar else { return }
        let n = bar.elements.count
        guard n > 0 else { return }
        // macOS 27 names the desktop behind a fullscreen Space as current soon after opening.
        let home = follower == nil ? nil : bar.items.first { $0.id == bar.fullscreenHome }?.index
        let base = highlight?.index ?? home ?? bar.items.firstIndex { $0.isCurrent } ?? 0
        highlight = Target(bar: bar, index: ((base + delta) % n + n) % n)
        Self.log.notice("highlight \(self.highlight?.index ?? -1, privacy: .public)")
    }

    /// Whether `target` is the desktop you're on.
    func isCurrentDesktop(_ target: Target) -> Bool {
        target.bar.items.contains { $0.index == target.index && $0.isDesktop && $0.isCurrent }
    }

    func setHighlight(_ target: Target) {
        if isOpen, !isDragging { highlight = target }
    }

    /// Jumps to the n-th item (from 0) of the bar you're working on.
    func jumpHighlight(_ index: Int) {
        guard isOpen, !isDragging, let bar = workingBar, bar.elements.indices.contains(index) else { return }
        highlight = Target(bar: bar, index: index)
    }

    var hasHighlight: Bool { highlight != nil }

    /// Whether the bar you're working on shows its thumbnails and knows which
    /// one is the current Space, so a step starts from the right place.
    var knowsCurrent: Bool { workingBar?.items.contains { $0.isThumbnail && $0.isCurrent } ?? false }

    /// Whether the bars show thumbnails (they open as a row of titles).
    var isExpanded: Bool { bars.contains { $0.items.contains(where: \.isThumbnail) } }

    /// Goes to the highlighted Space: presses its thumbnail in the bar
    /// (Mission Control's own switch); if Mission Control is still open
    /// 0.6 s later, clicks the thumbnail; if still open after that, closes
    /// Mission Control and hands the Space to `fallback` (keyboard switching).
    ///
    /// `optionClick`: with ⌥ held, Mission Control goes to a desktop without
    /// closing, and only closes when that desktop is clicked below. Its
    /// thumbnails then slide up, so our names wait for that and do the same.
    func activateHighlight(optionClick: Bool = false, fallback: @escaping (SkyLight.SpaceID) -> Void) {
        guard isOpen, let highlight else { return }
        let bar = highlight.bar, index = highlight.index, frame = highlight.frame
        let item = bar.items.first { $0.index == index }
        let target = item?.id
        let staysOpen = optionClick && item?.isDesktop == true
        if staysOpen, item?.isCurrent == true { return } // ⌥-clicked where you already are: nothing to do
        if !staysOpen { leave("switching", to: highlight) }
        if bar.elements.indices.contains(index) {
            if !staysOpen { vanish("switch") }
            let result = AXUIElementPerformAction(bar.elements[index], kAXPressAction as CFString)
            Self.log.notice("switch: AXPress item \(index, privacy: .public) -> \(result.rawValue, privacy: .public)")
        }
        if MissionControlTree.isInWindowManager, let home = bar.fullscreenHome, let target, target != home {
            leaveFullscreen(home, on: bar.display, for: target, until: CACurrentMediaTime() + 2, opening: generation, fallback: fallback)
        }
        let generation = self.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                // (On macOS 27 not if it's open again: that is another matter.)
                guard let self, self.isOpen, self.follower == nil || self.generation == generation else { return }
                // macOS 27 ignores clicks we make in Mission Control.
                if let frame, !MissionControlTree.isInWindowManager {
                    Self.log.notice("switch: press didn't close Mission Control, clicking the thumbnail")
                    self.leave("switching", to: staysOpen ? nil : highlight)
                    Self.click(at: CGPoint(x: frame.midX, y: frame.midY))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.isOpen, self.follower == nil || self.generation == generation, let target else { return }
                        Self.log.notice("switch: click didn't work either, closing and using the shortcut")
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { fallback(target) }
                    }
                }
            }
        }
    }

    /// On macOS 27, pressing a thumbnail after Mission Control was opened from a
    /// fullscreen Space only closes it and goes back there (measured on 27.3.1).
    /// Once that has happened, switch with the shortcut. The window server names
    /// a desktop as current until then, so wait for the fullscreen Space.
    private func leaveFullscreen(_ home: SkyLight.SpaceID, on display: String, for target: SkyLight.SpaceID,
                                 until end: CFTimeInterval, opening: Int, fallback: @escaping (SkyLight.SpaceID) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                // Opened again: whatever is chosen there counts.
                guard let self, CACurrentMediaTime() < end, self.generation == opening else { return }
                guard !self.isOpen, SkyLight.currentSpace(displayUUID: display) == home else {
                    self.leaveFullscreen(home, on: display, for: target, until: end, opening: opening, fallback: fallback)
                    return
                }
                Self.log.notice("switch: back on the fullscreen Space, using the shortcut")
                fallback(target)
            }
        }
    }

    /// A plain left click (no modifiers, even while ⌥ is held), after which
    /// the pointer goes back to where it was.
    private static func click(at point: CGPoint) {
        let before = CGEvent(source: nil)?.location
        defer {
            if let before {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(before) }
            }
        }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = []
            event?.post(tap: .cghidEventTap)
        }
    }
}

/// The labels' move as a Space is closed, made from any thread: thumbnails set off
/// fast, and waiting for the main thread could cost the first frames.
private final class PreparedMove: @unchecked Sendable {
    private let moves: [(layer: CALayer, to: CGPoint)]
    private let gone: CALayer
    private let duration: CFTimeInterval
    private let timing: CAMediaTimingFunctionName
    private let lock = NSLock()
    private var done = false

    init(moves: [(CALayer, CGPoint)], gone: CALayer, duration: CFTimeInterval, timing: CAMediaTimingFunctionName) {
        self.moves = moves
        self.gone = gone
        self.duration = duration
        self.timing = timing
    }

    func go(began: CFTimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer, to) in moves {
            let a = CABasicAnimation(keyPath: "position")
            a.fromValue = layer.presentation()?.position ?? layer.position
            a.toValue = to
            a.duration = duration
            a.beginTime = layer.convertTime(began, from: nil)
            a.fillMode = .backwards
            a.timingFunction = CAMediaTimingFunction(name: timing)
            layer.position = to
            layer.add(a, forKey: "position")
        }
        gone.isHidden = true
        CATransaction.commit()
        CATransaction.flush()
    }
}

/// Finds out when the thumbnails set off after a click on + or on a thumbnail's
/// close button, off the main thread.
///
/// The Dock has the window server add or remove the Space, then sends the
/// thumbnails off, then answers us again: at once, or up to 31 ms later. Sending
/// them off takes it 35 messages or more within a millisecond (otherwise it sends
/// 5 at most), and its message count can be read at any time. Measured on macOS
/// 26: that tells the moment to within half a millisecond.
private final class BarWatch: @unchecked Sendable {
    private let list: AXUIElement
    private let adds: Bool
    private let onChange: @Sendable (_ began: CFTimeInterval) -> Void
    private let lock = NSCondition()
    private var began: CFTimeInterval?
    private var released: CFTimeInterval?
    private var stopped = false
    /// When the Dock sent the thumbnails off.
    private var burst: CFTimeInterval?
    /// Whether the window server's list of Spaces has changed.
    private var listed = false
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "missioncontrol")

    /// `onChange` gets when the thumbnails set off.
    init(list: AXUIElement, dock: pid_t, count: Int, adds: Bool, onChange: @escaping @Sendable (_ began: CFTimeInterval) -> Void) {
        self.list = list
        self.adds = adds
        self.onChange = onChange
        let before = Self.spaces()
        detach { [self] in
            let now = Self.spaces()
            guard !now.isEmpty, adds ? !now.isSubset(of: before) : !before.isSubset(of: now) else { return false }
            lock.withLock { listed = true }
            settle()
            return true
        }
        var sent: [(time: CFTimeInterval, count: Int32)] = []
        detach(every: 150, onTime: true) { [self] in
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(dock, PROC_PIDTASKINFO, 0, &info, size) == size else { return true }
            let now = CACurrentMediaTime()
            // Compared to a millisecond ago, or the last look if that's longer ago.
            sent.append((now, info.pti_messages_sent))
            while sent.count > 2, now - sent[1].time > 0.001 { sent.removeFirst() }
            guard lock.withLock({ released != nil }), info.pti_messages_sent &- sent[0].count >= 25 else { return false }
            lock.withLock { burst = now }
            settle()
            return true
        }
        detach { [self] in
            var now: CFIndex = 0
            guard AXUIElementGetAttributeValueCount(list, kAXChildrenAttribute as CFString, &now) == .success,
                  adds ? now > count : now == count - 1 && now > 0 else { return false }
            let answer = CACurrentMediaTime()
            usleep(500) // the other thread may be about to tell
            settle(answer: answer)
            return true
        }
    }

    private func settle(answer: CFTimeInterval? = nil) {
        lock.lock()
        // Not on the burst alone: the click may have come to nothing.
        guard began == nil, answer != nil || (!adds && listed && burst != nil) else { lock.unlock(); return }
        let start = burst ?? answer! - (adds ? 0.003 : 0.008)
        began = start
        lock.broadcast()
        lock.unlock()
        onChange(start)
        Self.log.notice("\(self.adds ? "added" : "closed", privacy: .public): known \(Int((CACurrentMediaTime() - start) * 1000), privacy: .public) ms after setting off\(self.burst == nil ? ", guessed" : "", privacy: .public)")
    }

    private static func spaces() -> Set<SkyLight.SpaceID> {
        Set(SkyLight.managedDisplaySpaces().flatMap { ($0["Spaces"] as? [[String: Any]] ?? []).compactMap { ($0["ManagedSpaceID"] as? NSNumber)?.uint64Value } })
    }

    /// Looks again and again until it's true, or nothing came of the click.
    /// Wakes the calling thread on time, however busy the Mac is. For brief looks.
    private static func runOnTime() {
        var base = mach_timebase_info()
        mach_timebase_info(&base)
        func ticks(_ ms: Double) -> UInt32 { UInt32(ms * 1_000_000 * Double(base.denom) / Double(base.numer)) }
        var policy = thread_time_constraint_policy(period: ticks(0.2), computation: ticks(0.05), constraint: ticks(0.15), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
            }
        }
    }

    private func detach(every pause: UInt32 = 500, onTime: Bool = false, _ look: @escaping () -> Bool) {
        Thread.detachNewThread { [self] in
            Thread.current.qualityOfService = .userInteractive
            if onTime { Self.runOnTime() }
            let start = CACurrentMediaTime()
            var pressed = start // last known to be
            while !lock.withLock({ stopped }) {
                if CGEventSource.buttonState(.combinedSessionState, button: .left) {
                    pressed = CACurrentMediaTime()
                } else {
                    lock.withLock { if released == nil { released = pressed } }
                }
                guard CACurrentMediaTime() - pressed < 0.4, pressed - start < 3 else { break }
                if look() { return }
                usleep(pause)
            }
            stop()
        }
    }

    func stop() { lock.withLock { stopped = true } }

    /// From a press (a question then may still be open at the click) until
    /// something comes of it.
    var isDue: Bool {
        let now = CACurrentMediaTime()
        return lock.withLock { began == nil && !stopped && (released.map { now - $0 < 0.08 } ?? (now - made < 1)) }
    }
    private let made = CACurrentMediaTime()

    /// When the thumbnails set off, if just now in this bar.
    func change(in list: AXUIElement, waitingUpTo timeout: TimeInterval) -> CFTimeInterval? {
        guard CFEqual(list, self.list) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if began == nil, !stopped { lock.wait(until: Date(timeIntervalSinceNow: timeout)) }
        return began.flatMap { CACurrentMediaTime() - $0 < 0.3 ? $0 : nil }
    }
}

struct BarItem: Equatable {
    /// Identifies its label for as long as the bar is open.
    let key: Int
    /// 0 for a Space the window server doesn't list yet.
    let id: SkyLight.SpaceID
    let index: Int
    let rect: CGRect
    /// Its title's place in the collapsed bar, where the thumbnail zooms from.
    let collapsedRect: CGRect?
    let name: String
    let style: SpaceStyle?
    let isCurrent: Bool
    let isDesktop: Bool

    static let collapsedHeight: CGFloat = 40
    /// From the thumbnails to the bar's bottom edge.
    static let gapBelow: CGFloat = 28
    /// How far below the pointer a thumbnail hangs when it was grabbed in its
    /// middle and pulled out of the bar. Measured: 54 pt for one whose middle is
    /// at 73 in its bar (an external display), 33.5 at 91 (a display with a notch).
    static func dragDrop(_ home: CGRect) -> CGFloat {
        54 - min(max((home.midY - 73) / (91 - 73), 0), 1) * (54 - 33.5)
    }

    /// Every thumbnail sits in the middle of a box this much wider on each side
    /// (read from the Dock's code). The boxes touch, and it's the box that stops
    /// at the end of the bar.
    static let margin: CGFloat = 16

    /// Middle of a thumbnail dragged `moved` points sideways from `home`, with
    /// its middle at height `y`. `ends`: those of the bar it's in, if any.
    static func draggedCenter(_ home: CGRect, moved: CGFloat, y: CGFloat, within ends: ClosedRange<CGFloat>?) -> CGPoint {
        var x = (home.minX + moved).rounded() + home.width / 2
        if let ends {
            let half = home.width / 2 + margin // the box keeps its size on any display
            x = max(min(x, ends.upperBound - half), ends.lowerBound + half)
        }
        return CGPoint(x: x, y: (y - home.height / 2).rounded() + home.height / 2)
    }

    /// The Dock gives a wrong place and size for a thumbnail from another display
    /// (as if drawn at that display's scale): goes by those beside it. Returns
    /// which one it corrected.
    static func correct(_ items: inout [BarItem], key: Int) -> Int? {
        guard let i = items.firstIndex(where: { $0.key == key }), items[i].isThumbnail,
              let beside = i > 0 ? items[i - 1] : items.dropFirst().first, beside.isThumbnail,
              abs(items[i].rect.width - beside.rect.width) > 1 else { return nil }
        let step = beside.rect.width + 2 * margin
        items[i] = items[i].moved(to: beside.rect.offsetBy(dx: i > 0 ? step : -step, dy: 0))
        return i
    }

    var isThumbnail: Bool { rect.height > Self.collapsedHeight }

    func moved(to x: CGFloat) -> BarItem {
        moved(to: CGRect(x: x, y: rect.minY, width: rect.width, height: rect.height))
    }

    func moved(to rect: CGRect) -> BarItem {
        BarItem(key: key, id: id, index: index, rect: rect,
                collapsedRect: collapsedRect, name: name, style: style, isCurrent: isCurrent, isDesktop: isDesktop)
    }
}

/// Our names in Mission Control's Spaces bar: every desktop thumbnail gets its
/// name drawn like its wallpaper label (macOS leaves our label windows out of
/// the thumbnails). The small titles of the collapsed bar stay as macOS draws
/// them; they only get the shortcut's highlight.
///
/// Core Animation layers rather than SwiftUI: the window server runs the zoom,
/// so it keeps its pace while the Dock and this app are busy opening or
/// closing Mission Control.
@MainActor
private final class SpacesBarOverlay: NSView {
    /// Matches the bar's own zoom and slide.
    nonisolated static let animationDuration: CFTimeInterval = 0.25
    /// Mission Control's own timings, measured on macOS 26. Thumbnails making
    /// room while one is dragged, and a dropped one going to its place:
    private static let shiftDuration: CFTimeInterval = 0.25
    private static let shiftTiming = CAMediaTimingFunctionName.default
    /// All of them when a Space is added:
    private nonisolated static let addDuration: CFTimeInterval = 1.0
    private static let addTiming = CAMediaTimingFunctionName.easeInEaseOut
    /// How long a move has been on screen by the time ours shows, had we drawn
    /// it the moment we looked; and since then, reading and drawing took time.
    private static let lead: CFTimeInterval = 0.025
    private var lead: CFTimeInterval { Self.lead + (lookedAt.map { min(CACurrentMediaTime() - $0, 0.2) } ?? 0) }
    /// When the bar was looked at for what is shown now.
    var lookedAt: CFTimeInterval?
    /// When the thumbnails set off for a Space being added or closed, if known.
    var moveBegan: CFTimeInterval?
    private var moveLead: CFTimeInterval { moveBegan.map { min(CACurrentMediaTime() - $0, 0.3) } ?? lead }
    /// Opened from a fullscreen app: the thumbnails are there right away,
    /// without sliding in.
    var opensAtOnce = false
    /// When Mission Control started opening, if that was noticed in time.
    var openingSince: CFTimeInterval?
    /// Time between the last two looks at the bar: what changed did so in between.
    var sinceLastRead: CFTimeInterval?
    /// Where a new Space's thumbnail starts (its center): the add button, if clicked.
    var newSpaceX: CGFloat?

    private final class ItemLayer: CALayer {
        var item: BarItem?
        var moveStarted: CFTimeInterval = 0
        var moveDuration: CFTimeInterval = 0
        /// What the label was last drawn from.
        var drawn: (name: String, style: SpaceStyle?, size: CGSize)?
        let label = CALayer()
        let ring = CALayer()
        /// The way in of a new Space, and when it ends.
        var slide: (from: CGPoint, to: CGPoint, began: CFTimeInterval)?
        var isSliding: Bool { slide.map { CACurrentMediaTime() < $0.began + SpacesBarOverlay.addDuration } ?? false }
    }
    private var layers: [Int: ItemLayer] = [:] // by key
    /// Holds them all, so a dragged thumbnail can cover them.
    let names = CALayer()
    /// On macOS 27 ThumbnailFollower places the labels on the thumbnails.
    private let isFollowed = MissionControlTree.isInWindowManager
    /// The dragged thumbnail's label, and the key of the one it stands in for.
    private var lifted: ItemLayer?
    private var liftedKey: Int?
    private var highlight: Int?
    /// Whether the titles in a collapsed bar can have the highlight.
    var highlightsTitles = true
    override var isFlipped: Bool { true }

    init(size: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: size))
        let root = CALayer()
        root.isGeometryFlipped = true // top-left origin, like the frames
        layer = root
        wantsLayer = true
        names.frame = CGRect(origin: .zero, size: size)
        root.addSublayer(names)
    }
    required init?(coder: NSCoder) { nil }

    /// Shows `items`. As the bar expands, all zoom in from above; later, a new
    /// Space's label shifts in from the right and the others move over.
    func show(_ items: [BarItem]) { inOneStep { update(items) } }

    /// The layer with an item's name.
    func label(_ key: Int) -> CALayer? { layers[key] }

    /// As `update`, without any motion. New labels stay hidden until they are
    /// placed, and fade in like the thumbnails.
    private func updateFollowed(_ items: [BarItem]) {
        let wanted = Dictionary(uniqueKeysWithValues: items.map { ($0.key, $0) })
        withoutActions {
            for (key, old) in layers where wanted[key]?.isThumbnail != old.item?.isThumbnail {
                layers[key] = nil
                old.removeFromSuperlayer()
            }
            for item in items {
                if let existing = layers[item.key] {
                    if existing.item != item { configure(existing, item) }
                    continue
                }
                let new = makeLayer()
                configure(new, item)
                new.isHidden = item.isThumbnail
                names.addSublayer(new)
                layers[item.key] = new
                // Slowly at first: where the thumbnails set off can't be told
                // for a frame or two, and they are hardly to be seen then either.
                // Not on macOS 27: a window with something animated in it is held
                // back until Mission Control is done moving.
                if item.isThumbnail, !opensAtOnce, !isFollowed { animate(new, "opacity", from: 0, to: 1, duration: 0.18, timing: .easeIn) }
            }
        }
    }

    private func update(_ items: [BarItem]) {
        if isFollowed { return updateFollowed(items) }
        let wasExpanded = layers.values.contains { $0.item?.isThumbnail == true }
        let known = Set(layers.keys)
        // A new Space pushes the others aside more slowly than other moves.
        let adding = wasExpanded && items.contains { !known.contains($0.key) && $0.key != liftedKey }
        let shift = adding ? Self.addDuration : Self.shiftDuration
        let timing = adding ? Self.addTiming : Self.shiftTiming
        let wanted = Dictionary(uniqueKeysWithValues: items.map { ($0.key, $0) })
        for (id, old) in layers where wanted[id] == nil || wanted[id]?.isThumbnail != old.item?.isThumbnail {
            layers[id] = nil
            if id == liftedKey { withoutActions { old.removeFromSuperlayer() }; continue } // pulled out
            // A closed Space's thumbnail is gone at once while the others stay.
            let closed = !items.isEmpty && wanted[id] == nil
            old.item?.isThumbnail == true && !closed ? zoomOut(old) : withoutActions { old.removeFromSuperlayer() }
        }
        for item in items {
            if let existing = layers[item.key] {
                guard let old = existing.item, old != item else { continue }
                // A new thumbnail still on its way in finishes that first, whatever
                // happens; only then it turns up on its way from its old place to
                // its next. (It jumps there. Measured: several added quickly.)
                let sliding = existing.isSliding
                let from = sliding ? existing.position : existing.presentation()?.position ?? existing.position
                configure(existing, item)
                // (Half a point off where we expected it isn't a move.)
                guard abs(old.rect.minX - item.rect.minX) > 1 || abs(old.rect.minY - item.rect.minY) > 1 || old.rect.size != item.rect.size else { continue }
                // The bar reports where the thumbnail will end up: glide there,
                // setting off at once like the thumbnail does. A correction on
                // the way (frames are read one by one) must not prolong the move.
                let now = CACurrentMediaTime()
                if moveBegan != nil || adding || now - existing.moveStarted > existing.moveDuration {
                    existing.moveStarted = now
                    existing.moveDuration = shift
                }
                let left = existing.moveDuration - (now - existing.moveStarted)
                animate(existing, "position", from: from, to: existing.position,
                        duration: max(left, 0.05), timing: timing, lead: moveLead)
                if sliding { keepSliding(existing, over: moveLead) }
            } else {
                let new = makeLayer()
                configure(new, item)
                withoutActions { names.addSublayer(new) } // or the whole overlay cross-fades
                layers[item.key] = new
                if item.key == liftedKey {
                    withoutActions { new.isHidden = true } // the lifted one stands in for it
                } else if item.isThumbnail {
                    if known.isEmpty { slideIn(new) } // open with the bar expanded already
                    else { wasExpanded && !known.contains(item.key) ? shiftIn(new) : zoomIn(new) }
                }
            }
        }
    }

    /// The move to `items` as a Space is closed, for when it happens. nil while
    /// a new thumbnail is still on its way in.
    func prepareMove(to items: [BarItem], without key: Int) -> PreparedMove? {
        guard let gone = layers[key], !layers.values.contains(where: \.isSliding) else { return nil }
        var moves: [(CALayer, CGPoint)] = []
        for item in items {
            guard let l = layers[item.key] else { return nil }
            moves.append((l, CGPoint(x: item.rect.midX, y: item.rect.midY)))
        }
        return PreparedMove(moves: moves, gone: gone, duration: Self.shiftDuration, timing: Self.shiftTiming)
    }

    /// Takes note of a prepared move that was made.
    func adopt(_ items: [BarItem], began: CFTimeInterval) {
        let keys = Set(items.map(\.key))
        for (key, l) in layers where !keys.contains(key) {
            layers[key] = nil
            withoutActions { l.removeFromSuperlayer() }
        }
        for item in items {
            guard let l = layers[item.key] else { continue }
            l.moveStarted = began
            l.moveDuration = Self.shiftDuration
            configure(l, item)
        }
    }

    /// The thumbnail seen at a point right now, and its frame.
    func item(at point: CGPoint) -> (index: Int, frame: CGRect)? {
        for l in layers.values {
            let frame = (l.presentation() ?? l).frame
            if let item = l.item, frame.contains(point) { return (item.index, frame) }
        }
        return nil
    }

    /// The thumbnail `key` is being dragged: its own label hides meanwhile.
    func setLifted(_ key: Int) {
        liftedKey = key
        withoutActions { layers[key]?.isHidden = true }
    }

    /// `thumbnail`: its size where it is now. The name keeps the size it has at home.
    func moveLifted(_ item: BarItem, to center: CGPoint, thumbnail size: CGSize) {
        withoutActions {
            if lifted == nil {
                let new = makeLayer()
                configure(new, item)
                new.ring.isHidden = true
                layer?.addSublayer(new)
                lifted = new
            }
            lifted?.position = center
            // The thumbnail is in front of the others, and their names.
            let hole = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            if names.mask == nil { (names.mask, liftedStrips) = makeMask(around: hole) }
            for (strip, rect) in zip(liftedStrips, around(hole)) { strip.frame = rect }
        }
    }

    /// Dropped: the thumbnail's own label takes over and glides to its place.
    /// False if the thumbnail isn't in this bar (yet).
    func settleLifted(_ key: Int) -> Bool {
        guard let own = layers[key] else { return false }
        let from = lifted?.position
        let mask = names.mask, strips = liftedStrips, hole = lifted?.frame
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak own] in // in place: no longer in front
            MainActor.assumeIsolated {
                guard let self else { return }
                self.withoutActions {
                    if mask != nil, self.names.mask === mask { self.names.mask = nil }
                    if let own, own.superlayer === self.layer { self.names.addSublayer(own) }
                }
            }
        }
        inOneStep {
            clearLifted()
            if let from {
                withoutActions {
                    names.mask = mask
                    layer?.addSublayer(own)
                }
                if let hole {
                    for (strip, (from, to)) in zip(strips, zip(around(hole), around(own.frame))) {
                        withoutActions { strip.frame = to }
                        animate(strip, "position", from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: to.midX, y: to.midY),
                                duration: Self.shiftDuration, timing: Self.shiftTiming, lead: Self.lead)
                        animate(strip, "bounds.size", from: from.size, to: to.size, duration: Self.shiftDuration, timing: Self.shiftTiming, lead: Self.lead)
                    }
                }
                own.moveStarted = CACurrentMediaTime()
                own.moveDuration = Self.shiftDuration
                animate(own, "position", from: from, to: own.position, duration: Self.shiftDuration, timing: Self.shiftTiming, lead: Self.lead)
            }
        }
        CATransaction.commit()
        return true
    }

    func clearLifted() {
        withoutActions {
            lifted?.removeFromSuperlayer()
            lifted = nil
            names.mask = nil
            if let liftedKey { layers[liftedKey]?.isHidden = false }
        }
        liftedKey = nil
    }

    // MARK: Behind the chosen Space

    /// What stays visible around the cut-out: above, below, left and right of
    /// it. Overlapping strips rather than a shape with a hole, as they follow
    /// the growing Space exactly.
    private var strips: [CALayer] = []
    /// The same for a dragged thumbnail.
    private var liftedStrips: [CALayer] = []

    private func around(_ hole: CGRect) -> [CGRect] {
        [CGRect(x: 0, y: 0, width: bounds.width, height: max(hole.minY, 0)),
         CGRect(x: 0, y: hole.maxY, width: bounds.width, height: max(bounds.height - hole.maxY, 0)),
         CGRect(x: 0, y: 0, width: max(hole.minX, 0), height: bounds.height),
         CGRect(x: hole.maxX, y: 0, width: max(bounds.width - hole.maxX, 0), height: bounds.height)]
    }

    /// Hides what's inside `hole`.
    func cut(_ hole: CGRect) {
        guard layer?.mask == nil else { return }
        withoutActions { (layer!.mask, strips) = makeMask(around: hole) }
    }

    private func makeMask(around hole: CGRect) -> (CALayer, [CALayer]) {
        let mask = CALayer()
        mask.frame = bounds
        let strips = around(hole).map { rect in
            let strip = CALayer()
            strip.backgroundColor = .black
            strip.frame = rect
            mask.addSublayer(strip)
            return strip
        }
        return (mask, strips)
    }

    /// Grows the cut-out to the whole screen as the Space does, which has got
    /// as far as `progress` by now.
    func growCut(from hole: CGRect, progress: CGFloat) { moveCut(from: hole, to: bounds, progress: progress) }

    /// Shrinks it from the whole screen, after which nothing is hidden.
    func shrinkCut(to hole: CGRect, progress: CGFloat) {
        CATransaction.begin()
        let mask = layer?.mask
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { if let self, self.layer?.mask === mask { self.uncut() } }
        }
        moveCut(from: bounds, to: hole, progress: progress)
        CATransaction.commit()
    }

    private func moveCut(from: CGRect, to: CGRect, progress: CGFloat) {
        let elapsed = Self.animationDuration * Self.easeInEaseOutTime(at: progress)
        inOneStep {
            for (strip, (from, to)) in zip(strips, zip(around(from), around(to))) {
                withoutActions { strip.frame = to }
                animate(strip, "position", from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: to.midX, y: to.midY), lead: elapsed)
                animate(strip, "bounds.size", from: from.size, to: to.size, lead: elapsed)
            }
        }
    }

    func uncut() { withoutActions { layer?.mask = nil } }

    /// When (0...1) an ease-in-ease-out animation gets to `progress`.
    private static func easeInEaseOutTime(at progress: CGFloat) -> CGFloat {
        func curve(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
        }
        var low: CGFloat = 0, high: CGFloat = 1
        for _ in 0..<20 {
            let t = (low + high) / 2
            if curve(t, 0, 1) < progress { low = t } else { high = t }
        }
        return curve(low, 0.42, 0.58)
    }

    /// Mission Control was cancelled: the bar slides up off the screen, and
    /// everything on it goes along.
    func slideOut(lead: CFTimeInterval = 0) {
        let leaving = Array(layers.values)
        layers = [:]
        // The bar's height: it ends 28 pt below its thumbnails.
        let distance = leaving.compactMap { $0.item.map { $0.rect.maxY + BarItem.gapBelow } }.max() ?? 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { leaving.forEach { $0.removeFromSuperlayer() } }
        for l in leaving {
            let from = l.presentation()?.position ?? l.position // may still be zooming in
            let to = CGPoint(x: l.position.x, y: l.position.y - distance)
            withoutActions { l.position = to }
            l.removeAnimation(forKey: "slide")
            animate(l, "position", from: from, to: to, lead: lead)
        }
        CATransaction.commit()
    }

    func clear() {
        uncut()
        layers = [:]
        lifted = nil
        liftedKey = nil
        highlight = nil
        // Without a cross-fade, which could show names that were cut out.
        withoutActions {
            names.mask = nil
            names.sublayers?.forEach { $0.removeFromSuperlayer() }
            layer?.sublayers?.forEach { if $0 !== names { $0.removeFromSuperlayer() } }
        }
    }

    func setHighlight(_ index: Int?) {
        highlight = index
        withoutActions { for l in layers.values { l.ring.isHidden = !(l.item.map(isHighlighted) ?? false) } }
    }

    private func isHighlighted(_ item: BarItem) -> Bool { item.index == highlight && (item.isThumbnail || highlightsTitles) }

    // MARK: Layers

    private func makeLayer() -> ItemLayer {
        let l = ItemLayer()
        l.addSublayer(l.label)
        l.ring.cornerRadius = 4
        l.ring.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        l.addSublayer(l.ring)
        return l
    }

    private func configure(_ l: ItemLayer, _ item: BarItem) {
        withoutActions {
            l.item = item
            l.bounds = CGRect(origin: .zero, size: item.rect.size)
            l.position = CGPoint(x: item.rect.midX, y: item.rect.midY)
            // Like Mission Control's frame around the current Space: a border
            // hugging the thumbnail, in ⌘Tab's translucent white.
            let width: CGFloat = item.isThumbnail ? 4 : 3
            l.ring.frame = l.bounds.insetBy(dx: -width, dy: -width)
            l.ring.borderWidth = width
            l.ring.isHidden = !isHighlighted(item)
            l.label.frame = l.bounds
            let scale = window?.backingScaleFactor ?? 2
            l.label.contentsScale = scale
            if let d = l.drawn, d.name == item.name, d.style == item.style, d.size == item.rect.size { return }
            l.drawn = (item.name, item.style, item.rect.size)
            let settings = SettingsStore.shared
            // On macOS 27 the name is in the thumbnail itself (ThumbnailNames).
            if item.isThumbnail, !isFollowed, settings.showInMissionControl, item.isDesktop || settings.showFullscreenInMissionControl {
                let renderer = ImageRenderer(content: ThumbnailName(item: item))
                renderer.scale = scale
                l.label.contents = renderer.cgImage
            } else {
                l.label.contents = nil
            }
        }
    }

    // MARK: Zoom

    private func collapsed(_ item: BarItem) -> (position: CGPoint, scale: CGFloat) {
        let to = item.rect
        let from = item.collapsedRect ?? to.insetBy(dx: to.width * 0.3, dy: to.height * 0.3)
        return (CGPoint(x: from.midX, y: from.midY),
                min(from.width / max(to.width, 1), from.height / max(to.height, 1)))
    }

    private func zoomIn(_ l: ItemLayer) {
        guard let item = l.item else { return }
        // As measured on macOS 26: thumbnails slide down from behind the
        // screen's top edge at full size, each starting beside its title.
        let start = CGPoint(x: item.collapsedRect?.midX ?? (bounds.midX + (l.position.x - bounds.midX) / 2), y: -4)
        // They set off when the bar changed, not when we noticed.
        let lead = min(0.018 + 0.75 * (sinceLastRead ?? 0.016), 0.1)
        animate(l, "position", from: start, to: l.position, lead: lead)
    }

    /// Mission Control opens with the bar expanded (the pointer, perhaps with a
    /// window, at the top of the screen): the whole bar slides down, the
    /// opposite of slideOut. Noticed late, that's over and the names are there.
    private func slideIn(_ l: ItemLayer) {
        guard !opensAtOnce, let item = l.item, let openingSince else { return }
        let lead = CACurrentMediaTime() - openingSince
        guard lead < Self.animationDuration else { return }
        let start = CGPoint(x: l.position.x, y: l.position.y - item.rect.maxY - BarItem.gapBelow)
        animate(l, "position", from: start, to: l.position, lead: lead)
    }

    /// A Space added while the bar is open comes out of the + button clicked for
    /// it. Added some other way, it is in its place at once.
    private func shiftIn(_ l: ItemLayer) {
        guard let newSpaceX else { return }
        let from = CGPoint(x: newSpaceX, y: l.position.y)
        l.moveStarted = CACurrentMediaTime()
        l.moveDuration = Self.addDuration
        let lead = moveLead
        l.slide = (from, l.position, CACurrentMediaTime() - lead)
        animate(l, "position", from: from, to: l.position, duration: Self.addDuration, timing: Self.addTiming, lead: lead, as: "slide")
    }

    /// Shows the rest of the way in rather than the move that set off `lead` ago.
    /// Of two animations the one that began last is seen, so the rest goes into
    /// a group that begins just after the move.
    private func keepSliding(_ l: ItemLayer, over lead: CFTimeInterval) {
        guard let slide = l.slide else { return }
        let begin = CACurrentMediaTime() - lead + 0.0005, gone = begin - slide.began
        guard gone < Self.addDuration else { return }
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = slide.from
        a.toValue = slide.to
        a.duration = Self.addDuration
        a.timingFunction = CAMediaTimingFunction(name: Self.addTiming)
        a.beginTime = -gone
        let rest = CAAnimationGroup()
        rest.animations = [a]
        rest.beginTime = l.convertTime(begin, from: nil)
        rest.duration = Self.addDuration - gone
        rest.fillMode = .backwards
        l.add(rest, forKey: "slide")
    }

    private func zoomOut(_ l: ItemLayer) {
        guard let item = l.item else { return }
        let end = collapsed(item)
        let now = l.presentation() ?? l // may still be zooming in
        let scale = now.value(forKeyPath: "transform.scale.x") as? CGFloat ?? 1
        let position = now.position, opacity = now.opacity
        CATransaction.begin()
        CATransaction.setCompletionBlock { l.removeFromSuperlayer() }
        withoutActions {
            l.position = end.position
            l.transform = CATransform3DMakeScale(end.scale, end.scale, 1)
            l.opacity = 0
        }
        animate(l, "position", from: position, to: end.position)
        animate(l, "transform.scale", from: scale, to: end.scale)
        animate(l, "opacity", from: opacity, to: 0)
        CATransaction.commit()
    }

    private func animate(_ l: CALayer, _ key: String, from: Any, to: Any,
                         duration: CFTimeInterval = animationDuration, timing: CAMediaTimingFunctionName = .easeInEaseOut,
                         lead: CFTimeInterval = 0, as name: String? = nil) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        if lead != 0 { a.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - lead }
        a.fillMode = .backwards // if it's yet to begin
        a.timingFunction = CAMediaTimingFunction(name: timing)
        l.add(a, forKey: name ?? key)
    }

    /// Puts changes and the animations leading up to them on screen together.
    /// Otherwise a change shows at once and its animation a frame later: the
    /// label would flash at its destination first.
    private func inOneStep(_ body: () -> Void) {
        CATransaction.begin()
        body()
        CATransaction.commit()
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

/// A desktop's name, sized for its thumbnail like the wallpaper label is for
/// the desktop.
private struct ThumbnailName: View {
    let item: BarItem
    private let settings = SettingsStore.shared

    init(item: BarItem) { self.item = item }

    var body: some View {
        ThumbnailNameText(name: item.name, style: item.style, picture: item.rect.size)
            .position(x: item.rect.width / 2, y: item.rect.height * settings.desktopPosition.yFraction)
            .frame(width: item.rect.width, height: item.rect.height)
    }
}

struct ThumbnailNameText: View {
    let name: String
    let style: SpaceStyle?
    /// How large the thumbnail is.
    let picture: CGSize
    private let settings = SettingsStore.shared

    init(name: String, style: SpaceStyle?, picture: CGSize) { (self.name, self.style, self.picture) = (name, style, picture) }

    var body: some View {
        Text(name)
            .font((style ?? SpaceStyle()).font(size: picture.height * settings.desktopSize, weight: settings.desktopWeight.fontWeight))
            .foregroundStyle(style?.nsColor.map(Color.init(nsColor:)) ?? settings.color)
            .shadow(color: .black.opacity(settings.textShadow ? 0.35 : 0), radius: 2)
            .lineLimit(1)
            .minimumScaleFactor(0.3)
            .frame(maxWidth: picture.width * 0.9)
    }
}
