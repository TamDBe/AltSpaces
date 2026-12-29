import AppKit
import SwiftUI
import os

/// Shows a Space's name centered above all apps as you arrive on it.
///
/// Each Space gets its own borderless, click-through window that belongs to that
/// Space alone. While the Space is inactive its label is left fully visible, so
/// when you switch to it the window server slides the label in together with the
/// rest of the Space, however the switch was triggered. Once the Space is active
/// the label holds briefly, then fades out; when you leave, it is made visible
/// again (off-screen by then) ready for the next arrival.
@MainActor
final class SpaceSwitchHUD {
    nonisolated private static let enabledKey = "flashNameOnSwitch"

    nonisolated static var storedIsEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// All flashing ("Flash Space name when switching").
    var isEnabled: Bool {
        get { Self.storedIsEnabled }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) } // caller then calls prepare()
    }

    /// Whether Spaces of this kind get a flash label. Fullscreen app Spaces
    /// also have their own switch.
    private func wants(_ kind: SpaceInfo.Kind) -> Bool {
        switch kind {
        case .desktop: isEnabled
        case .fullscreen: isEnabled && SettingsStore.shared.flashFullscreen
        case .other: false
        }
    }

    /// How long the name takes to fade after arriving (Settings).
    private var fadeDuration: TimeInterval { SettingsStore.shared.flashFade }

    private final class Label {
        let window: NSWindow
        let model: SpaceSwitchHUDModel
        let isFullscreen: Bool
        var fadeWork: DispatchWorkItem?
        /// When this label last started showing on arrival.
        var shownAt: Date?
        init(window: NSWindow, model: SpaceSwitchHUDModel, isFullscreen: Bool) {
            self.window = window; self.model = model; self.isFullscreen = isFullscreen
        }
    }

    private var labels: [SkyLight.SpaceID: Label] = [:]
    /// The Space each display is showing, by display. (Every display has its
    /// own; a label on any of them must be hidden once it has faded.)
    private var active: [String: SkyLight.SpaceID] = [:]
    private func isShown(_ id: SkyLight.SpaceID) -> Bool { active.values.contains(id) }
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "flash")

    /// Above app windows (and a desktop label on top of them), but still owned by
    /// one Space (unlike desktop level).
    static let level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    /// While Mission Control is open on macOS 27: in front of app windows, its
    /// thumbnails would leave some of those out (see floatingLabelFrame). The
    /// names aren't shown there anyway.
    var isBehindApps = false {
        didSet {
            guard isBehindApps != oldValue else { return }
            for label in labels.values { label.window.level = level }
            updateBehavior()
        }
    }
    /// Also when Accessibility access may have been given or taken away.
    private func updateBehavior() {
        guard MissionControlTree.isInWindowManager else { return }
        let isOpen = Self.isOpen(isBehindApps)
        for label in labels.values {
            let behavior = Self.behavior(inMissionControl: isOpen, fullscreen: label.isFullscreen)
            if label.window.collectionBehavior != behavior { label.window.collectionBehavior = behavior }
        }
    }
    private static func isOpen(_ isBehindApps: Bool) -> Bool? { isBehindApps || Accessibility.isTrusted ? isBehindApps : nil }
    private static func behavior(inMissionControl isOpen: Bool?, fullscreen: Bool) -> NSWindow.CollectionBehavior {
        [MissionControlTree.floatingLabelBehavior(inMissionControl: isOpen), .ignoresCycle, fullscreen ? .fullScreenAuxiliary : .fullScreenNone]
    }
    private var level: NSWindow.Level { isBehindApps ? DesktopLabelController.desktopLevel : Self.level }

    /// While true (e.g. Create Spaces Now has Mission Control open), Space
    /// changes are only tracked, never shown; `resume()` resyncs afterwards.
    private(set) var isSuspended = false

    /// A display changed Space (reported after the slide has finished).
    /// `quiet` (used at launch) prepares the label without showing it.
    func spaceDidChange(to space: SpaceInfo, name: String, style: SpaceStyle?, screen: NSScreen?, quiet: Bool = false) {
        let previous = active[space.displayUUID]
        active[space.displayUUID] = space.id // tracked even while off, so turning it on starts in sync
        Self.log.notice("arrive space=\(space.id, privacy: .public) from=\(previous.map(String.init) ?? "-", privacy: .public) quiet=\(quiet, privacy: .public) suspended=\(self.isSuspended, privacy: .public)")
        if isSuspended { return }

        // Labels must stay on their own Space; fix any that drifted.
        for (id, other) in labels where id != space.id { ensureOwned(other, by: id) }

        if isQuiet { // gone to with Mission Control
            resting.formUnion([previous, space.id].compactMap { $0 })
            labels[space.id].map {
                $0.model.name = name
                $0.model.style = style
                hideNow($0)
            }
            return
        }

        // The Space we left: its label is off-screen now; make it visible again
        // so it slides in with that Space next time.
        if let previous, previous != space.id, !isShown(previous), let label = labels[previous] {
            label.fadeWork?.cancel()
            label.shownAt = nil
            // Only if it is still on its Space: when an app leaves fullscreen its
            // Space is destroyed and macOS moves the label onto the desktop you
            // return to, where it must not appear.
            if SkyLight.spaces(forWindows: [CGWindowID(label.window.windowNumber)]) == [previous] {
                label.window.alphaValue = 1
            } else {
                Self.log.notice("label for space=\(previous, privacy: .public) left its Space (Space closed?); removing")
                close(previous)
            }
        }
        // Only shown behind Mission Control, not gone to: no flash.
        if endReveal(on: space.displayUUID), isMissionControlOpen(), space.kind == .desktop {
            if let label = labels[space.id] {
                label.model.name = name
                label.model.style = style
                hideNow(label)
            }
            // Nor for the app, if that's where you go back to.
            if let previous {
                labels[previous].map(hideNow)
                cameFrom[space.displayUUID] = (previous, space.id, Date())
            }
            return
        }
        if let (home, desktop, _) = cameFrom.removeValue(forKey: space.displayUUID) {
            if space.id == home, previous == desktop {
                labels[home].map(hideNow)
                return
            }
            if !isShown(home) { labels[home]?.window.alphaValue = 1 }
        }
        guard wants(space.kind) else { return }

        guard let label = labels[space.id] else {
            // Not prepared ahead (e.g. a brand-new Space): create it here.
            guard let screen = screen ?? NSScreen.main else { return }
            let label = makeLabel(name: name, on: screen, space: space.id, fullscreen: space.kind == .fullscreen)
            label.model.style = style
            labels[space.id] = label
            // A brand-new fullscreen Space means an app just entered fullscreen:
            // no flash then (it will slide in on later visits).
            if quiet || space.kind == .fullscreen {
                hideNow(label)
            } else {
                show(label)
            }
            return
        }
        label.model.name = name
        label.model.style = style
        ensureOwned(label, by: space.id)
        if quiet { hideNow(label); return }
        // Already shown for this arrival: don't flash it a second time.
        if let shownAt = label.shownAt, Date().timeIntervalSince(shownAt) < fadeDuration + 0.5 {
            Self.log.notice("repeat arrival space=\(space.id, privacy: .public) ignored")
            return
        }
        show(label)
    }

    // MARK: Mission Control

    /// Mission Control is open or just closed, and switching there doesn't flash
    /// (Settings): all labels are hidden, as a Space picked there comes with its label.
    private var isQuiet = false
    private var quietRound = 0
    /// Labels to make visible again afterwards.
    private var resting: Set<SkyLight.SpaceID> = []

    var isMissionControlOpen: () -> Bool = { false }

    func missionControlDidOpen() {
        guard !isSuspended, !SettingsStore.shared.flashFromMissionControl else { return }
        quietRound += 1
        if !isQuiet { resting = [] }
        isQuiet = true
        resting.formUnion(revealing.values.joined())
        for (id, label) in labels {
            if label.window.alphaValue > 0 { resting.insert(id) }
            hideNow(label)
        }
    }

    private func endQuiet() {
        isQuiet = false
        for id in resting where !isShown(id) {
            // Not if its Space was closed: the label is on another one by now.
            guard let label = labels[id],
                  SkyLight.spaces(forWindows: [CGWindowID(label.window.windowNumber)]) == [id] else { continue }
            label.shownAt = nil
            label.window.alphaValue = 1
        }
        resting = []
    }

    /// Labels hidden for as long as it isn't known which desktop shows up, by display.
    private var revealing: [String: [SkyLight.SpaceID]] = [:]

    /// Mission Control opens from a fullscreen app: as the app shrinks, macOS
    /// puts one of the display's desktops behind it. Which one it only tells
    /// afterwards, so until then none of their labels may show.
    func willReveal(desktops: [SkyLight.SpaceID], on display: String) {
        guard !isSuspended else { return }
        let hidden = desktops.filter { !isShown($0) && labels[$0] != nil }
        for id in hidden { labels[id].map(hideNow) }
        revealing[display] = hidden
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in // closed again right away
            MainActor.assumeIsolated { _ = self?.endReveal(on: display) }
        }
    }

    /// It wasn't Mission Control opening (an app is leaving fullscreen, say): the
    /// desktop sliding in has its label after all.
    func willNotReveal() {
        guard !isSuspended, !revealing.isEmpty else { return }
        Self.log.notice("not Mission Control: labels back")
        for display in Array(revealing.keys) { _ = endReveal(on: display) }
    }

    /// The fullscreen Space Mission Control was opened from and the desktop
    /// macOS put behind it, by display, until one of them is really gone to.
    private var cameFrom: [String: (home: SkyLight.SpaceID, desktop: SkyLight.SpaceID, since: Date)] = [:]

    /// Closed on that desktop, perhaps: then the app's label is needed again.
    /// Going back to the app is reported a moment after closing, so wait for it.
    func missionControlDidClose() {
        let closed = Date()
        let round = quietRound
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isQuiet, self.quietRound == round { self.endQuiet() }
                for (display, entry) in self.cameFrom where entry.since < closed {
                    self.cameFrom[display] = nil
                    if !self.isShown(entry.home) { self.labels[entry.home]?.window.alphaValue = 1 }
                }
            }
        }
    }

    /// The other desktops' labels are ready to slide in again.
    private func endReveal(on display: String) -> Bool {
        guard let hidden = revealing.removeValue(forKey: display) else { return false }
        if !isQuiet { for id in hidden where !isShown(id) { labels[id]?.window.alphaValue = 1 } }
        return true
    }

    /// Keeps every label's text and style current, prepares labels for Spaces
    /// not visited yet (placed on their Space, visible once settled, so even
    /// the first visit slides in), and drops labels no longer wanted. Never flashes.
    func update(spaces: [SpaceInfo], store: SpaceStore, screens: DesktopLabelController) {
        let live = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        let displays = Set(spaces.map(\.displayUUID))
        active = active.filter { displays.contains($0.key) } // disconnected ones
        for (id, label) in labels {
            if let space = live[id], wants(space.kind), isShown(id) || !screens.isAway(label.window.frame, from: space) {
                label.model.name = store.displayName(for: space)
                label.model.style = store.style(for: space)
            } else {
                close(id)
            }
        }
        updateBehavior()
        guard !isSuspended else { return }
        for space in spaces where wants(space.kind) && labels[space.id] == nil && !isShown(space.id) && !space.isCurrent {
            guard let screen = screens.screen(forDisplay: space.displayUUID) ?? NSScreen.main else { continue }
            let label = makeLabel(name: store.displayName(for: space), on: screen, space: space.id,
                                  fullscreen: space.kind == .fullscreen, alpha: 0)
            label.model.style = store.style(for: space)
            guard SkyLight.moveWindow(CGWindowID(label.window.windowNumber), toSpace: space.id) else {
                Self.log.notice("could not place label on space=\(space.id, privacy: .public)")
                label.window.close() // falls back to creating it on first visit
                continue
            }
            labels[space.id] = label
            revealWhenSettled(space.id)
        }
    }

    /// (Re)builds labels after a flash setting changed, so the very next swipe
    /// slides the name in: the current Space's label hidden, the others placed
    /// on their Spaces and armed once settled. Labels no longer wanted go.
    func prepare(spaces: [SpaceInfo], store: SpaceStore, screens: DesktopLabelController) {
        syncActive(spaces)
        for current in spaces where current.isCurrent {
            if wants(current.kind), labels[current.id] == nil,
               let screen = screens.screen(forDisplay: current.displayUUID) ?? NSScreen.main {
                let label = makeLabel(name: store.displayName(for: current), on: screen, space: current.id,
                                      fullscreen: current.kind == .fullscreen, alpha: 0)
                label.model.style = store.style(for: current)
                labels[current.id] = label
            }
        }
        update(spaces: spaces, store: store, screens: screens)
    }

    private func syncActive(_ spaces: [SpaceInfo]) {
        active = Dictionary(spaces.filter(\.isCurrent).map { ($0.displayUUID, $0.id) }, uniquingKeysWith: { $1 })
    }

    func suspend() {
        isSuspended = true
        Self.log.notice("suspended")
    }

    /// Ends a suspension without flashing: labels of Spaces on screen hidden,
    /// every other Space's label ready to slide in.
    func resume(spaces: [SpaceInfo]) {
        isSuspended = false
        isQuiet = false
        syncActive(spaces)
        for (id, label) in labels {
            label.fadeWork?.cancel()
            label.shownAt = nil
            ensureOwned(label, by: id)
            label.window.alphaValue = isShown(id) ? 0 : 1
        }
        Self.log.notice("resumed, showing \(self.active.values.map(String.init).joined(separator: ","), privacy: .public)")
    }

    var slidingLabels: [MissionControlSlide.Label] {
        labels.compactMap { id, label in
            guard let view = label.window.contentView?.subviews.first, let screen = label.window.screen else { return nil }
            return .init(space: id, view: view, screen: screen)
        }
    }

    /// Displays changed: rebuild.
    func reset() { removeAll() }

    /// The names' size or place changed.
    func layOut() {
        for label in labels.values { if let screen = label.window.screen { layOut(label.window, on: screen) } }
    }
    private func layOut(_ window: NSWindow, on screen: NSScreen) {
        guard MissionControlTree.isInWindowManager else { return }
        let settings = SettingsStore.shared
        MissionControlTree.layOutFloatingLabel(window, on: screen.frame, size: settings.flashSize, position: settings.desktopPosition.yFraction)
    }

    // MARK: Showing and hiding

    private func show(_ label: Label) {
        label.fadeWork?.cancel()
        label.window.alphaValue = 1
        label.shownAt = Date()
        let fade = fadeDuration
        let work = DispatchWorkItem { [weak window = label.window] in
            guard let window else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fade
                window.animator().alphaValue = 0
            }
        }
        label.fadeWork = work
        DispatchQueue.main.async(execute: work) // once it's on screen in full
    }

    private func hideNow(_ label: Label) {
        label.fadeWork?.cancel()
        label.window.alphaValue = 0
    }

    /// A label prepared for another Space stays hidden until the window server
    /// has settled it there (a new window can briefly revert to the active Space).
    private func revealWhenSettled(_ id: SkyLight.SpaceID, attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt < 3 ? 0.15 : 0.5)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let label = self.labels[id], !self.isShown(id), !self.isSuspended else { return }
                self.ensureOwned(label, by: id)
                let owners = SkyLight.spaces(forWindows: [CGWindowID(label.window.windowNumber)])
                if owners == [id] {
                    if attempt < 2 { self.revealWhenSettled(id, attempt: attempt + 1); return }
                    if self.isQuiet { self.resting.insert(id) } else { label.window.alphaValue = 1 }
                } else if attempt >= 6 {
                    Self.log.notice("label for space=\(id, privacy: .public) would not stay; dropping")
                    self.close(id)
                } else {
                    self.revealWhenSettled(id, attempt: attempt + 1)
                }
            }
        }
    }

    /// Puts a label back on its own Space if macOS placed it elsewhere.
    private func ensureOwned(_ label: Label, by id: SkyLight.SpaceID) {
        let wid = CGWindowID(label.window.windowNumber)
        let owners = SkyLight.spaces(forWindows: [wid])
        guard !owners.isEmpty, owners != [id] else { return }
        let moved = SkyLight.moveWindow(wid, toSpace: id)
        Self.log.notice("label for space=\(id, privacy: .public) was on \(owners, privacy: .public); moved=\(moved, privacy: .public)")
    }

    /// Our window on a Space.
    func window(on id: SkyLight.SpaceID) -> CGWindowID? { labels[id].map { CGWindowID($0.window.windowNumber) } }

    /// The Space went to another display: its label there is made anew.
    func moved(_ id: SkyLight.SpaceID) { close(id) }

    private func close(_ id: SkyLight.SpaceID) {
        guard let label = labels.removeValue(forKey: id) else { return }
        label.fadeWork?.cancel()
        label.window.close()
    }

    private func removeAll() {
        labels.values.forEach { $0.fadeWork?.cancel(); $0.window.close() }
        labels.removeAll()
    }

    /// A label window must only ever be seen on its own Space. macOS sometimes
    /// pulls AltSpaces' windows onto the active Space (seen on Desktop 1, where
    /// the Settings window lives); the moment such a window becomes visible on
    /// the wrong Space, hide it, send it back, and show it again once settled.
    private func guardDrift(_ window: NSWindow, space id: SkyLight.SpaceID) {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, window.occlusionState.contains(.visible),
                      self.labels[id]?.window === window else { return }
                let wid = CGWindowID(window.windowNumber)
                let owners = SkyLight.spaces(forWindows: [wid])
                guard !owners.isEmpty, owners != [id] else { return }
                window.alphaValue = 0
                let moved = SkyLight.moveWindow(wid, toSpace: id)
                Self.log.notice("drift: label for space=\(id, privacy: .public) showed on \(owners, privacy: .public); hidden, moved back=\(moved, privacy: .public)")
                self.revealWhenSettled(id)
            }
        }
    }

    private func makeLabel(name: String, on screen: NSScreen, space id: SkyLight.SpaceID, fullscreen: Bool = false, alpha: CGFloat = 1) -> Label {
        let model = SpaceSwitchHUDModel(name: name)
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = level
        // No .canJoinAllSpaces: the window must belong to this Space only.
        // .stationary keeps macOS from dragging it to the active Space when
        // AltSpaces becomes the active app (tested: floating windows without it
        // were pulled over, with it they stayed).
        // Fullscreen app Spaces only admit .fullScreenAuxiliary windows (tested:
        // without it the window is put on Desktop 1 instead).
        window.collectionBehavior = Self.behavior(inMissionControl: Self.isOpen(isBehindApps), fullscreen: fullscreen)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: SpaceSwitchHUDView(model: model))
        host.sizingOptions = [] // never let SwiftUI resize the window
        host.frame = NSRect(origin: .zero, size: screen.frame.size)
        // In a plain container, so Mission Control's swipe can move the text
        // inside the window (MissionControlSlide).
        let container = NSView(frame: host.frame)
        container.addSubview(host)
        window.contentView = container
        window.setFrame(screen.frame, display: false)
        layOut(window, on: screen)
        window.alphaValue = alpha
        window.orderFrontRegardless()
        SpaceLabelWindow.bind(window)
        guardDrift(window, space: id)
        return Label(window: window, model: model, isFullscreen: fullscreen)
    }
}

@MainActor
final class SpaceSwitchHUDModel: ObservableObject {
    @Published var name: String
    @Published var style: SpaceStyle?
    init(name: String) { self.name = name }
}

/// The bright name shown over apps, styled from Settings. Uses the desktop
/// label's weight and position so the two line up.
struct SpaceSwitchHUDView: View {
    @ObservedObject var model: SpaceSwitchHUDModel
    @ObservedObject var settings = SettingsStore.shared

    var body: some View {
        SpaceNameText(name: model.name, sizeFraction: settings.flashSize,
                      opacity: settings.flashOpacity, weight: settings.desktopWeight.fontWeight,
                      position: settings.desktopPosition, style: model.style, settings: settings)
    }
}
