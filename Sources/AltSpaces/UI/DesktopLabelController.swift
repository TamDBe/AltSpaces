import AppKit
import SwiftUI

/// Draws each Space's name in giant type on the desktop, above the wallpaper
/// and below desktop icons and app windows, or over them all (Settings).
///
/// One window per Space, created the first time that Space is active and owned
/// by it alone, so during a switch the old name slides out with the old Space
/// and the new name slides in with the new one. (Checked on macOS 26: a window
/// one level above the desktop without .canJoinAllSpaces belongs to one Space.)
/// The above-all-apps name on arrival is SpaceSwitchHUD.
@MainActor
final class DesktopLabelController {
    nonisolated private static let enabledKey = "showDesktopLabel"
    static let desktopLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)

    nonisolated static var storedIsEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    var isEnabled: Bool {
        get { Self.storedIsEnabled }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if !newValue { removeAll() }
        }
    }

    /// Over app windows, in Mission Control too (its Spaces bar is above that).
    private var level: NSWindow.Level { SettingsStore.shared.desktopLabelOnTop ? .floating : Self.desktopLevel }

    func updateLevel() {
        for overlay in overlays.values where overlay.window.level != level { overlay.window.level = level }
    }

    /// macOS 27: a name is shown on its desktop, but its window *is* far off all
    /// displays. Mission Control draws its thumbnails from where windows are:
    /// there the name would be a second one, and hide the app windows behind it
    /// (see floatingLabelFrame). On the desktop it stays through all of it.
    private static let away: CGFloat = MissionControlTree.isInWindowManager ? 60_000 : 0

    @MainActor private struct Overlay {
        let window: NSWindow
        let model: DesktopLabelModel
        let screen: NSScreen

        /// Shows the window on its display, wherever it is. True if it already was.
        /// AppKit passes a new window's frame on a little later, which undoes this:
        /// so it takes more than one go.
        @discardableResult func place() -> Bool {
            guard DesktopLabelController.away != 0 else { return true }
            let id = CGWindowID(window.windowNumber), top = NSScreen.screens.first?.frame.maxY ?? 0
            let shown = CGRect(origin: CGPoint(x: screen.frame.minX, y: top - screen.frame.maxY), size: screen.frame.size)
            if SkyLight.frame(ofWindow: id) == shown { return true }
            SkyLight.setTransform(CGAffineTransform(translationX: -shown.minX, y: -shown.minY), ofWindow: id)
            return false
        }
    }

    /// Keyed by Space. Each window belongs to its own Space (no .canJoinAllSpaces),
    /// so the window server slides the name in and out together with the Space.
    private var overlays: [SkyLight.SpaceID: Overlay] = [:]

    /// Gives the current Space a label the first time it is visited, keeps every
    /// label's text current, and drops labels of Spaces that are gone.
    func update(spaces: [SpaceInfo], current: SpaceInfo?, store: SpaceStore) {
        guard isEnabled else { return }
        let live = Dictionary(uniqueKeysWithValues: spaces.filter(Self.isLabeled).map { ($0.id, $0) })

        for (id, overlay) in overlays {
            // A label created while macOS misreported the current Space (e.g. during
            // Mission Control) lives on the wrong Space: drop it, it is recreated
            // on the next real visit.
            let wid = CGWindowID(overlay.window.windowNumber)
            let owners = SkyLight.spaces(forWindows: [wid])
            if live[id] != nil, !owners.isEmpty, owners != [id], !SkyLight.moveWindow(wid, toSpace: id) {
                NSLog("AltSpaces: desktop label for Space \(id) was on Spaces \(owners); closing it")
                overlay.window.close()
                overlays[id] = nil
                continue
            }
            overlay.place()
            if let space = live[id], !isAway(overlay.screen.frame, from: space) {
                overlay.model.name = store.displayName(for: space)
                overlay.model.style = store.style(for: space)
            } else {
                overlay.window.close()
                overlays[id] = nil
            }
        }

        // Every desktop Space gets its label up front. A window joins the active
        // Space when created; labels for other Spaces are then moved there.
        for space in spaces where Self.isLabeled(space) && overlays[space.id] == nil {
            guard let screen = screen(forDisplay: space.displayUUID) else { continue }
            let isCurrent = space.id == current?.id || space.isCurrent
            let overlay = makeOverlay(on: screen, name: store.displayName(for: space), space: space.id, visible: isCurrent,
                                      fullscreen: space.kind == .fullscreen)
            overlay.model.style = store.style(for: space)
            if Self.away != 0 {
                overlays[space.id] = overlay
                revealWhenPlaced(space.id)
                continue
            }
            if !isCurrent {
                guard SkyLight.moveWindow(CGWindowID(overlay.window.windowNumber), toSpace: space.id) else {
                    overlay.window.close() // falls back to creating it on first visit
                    continue
                }
                overlays[space.id] = overlay
                revealWhenSettled(space.id)
                continue
            }
            overlays[space.id] = overlay
        }
    }

    /// Desktops, and fullscreen apps when the label is set to go over those too.
    private static func isLabeled(_ space: SpaceInfo) -> Bool {
        let settings = SettingsStore.shared
        return space.kind == .desktop
            || (space.kind == .fullscreen && settings.desktopLabelOnTop && settings.desktopLabelOverFullscreen)
    }

    /// A label made for another Space stays hidden until the window server has
    /// settled it there (a new window can briefly revert to the active Space).
    private func revealWhenSettled(_ id: SkyLight.SpaceID, attempt: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt < 3 ? 0.15 : 0.5)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let overlay = self.overlays[id] else { return }
                let wid = CGWindowID(overlay.window.windowNumber)
                if SkyLight.spaces(forWindows: [wid]) != [id] { SkyLight.moveWindow(wid, toSpace: id) }
                if SkyLight.spaces(forWindows: [wid]) == [id], attempt >= 2 {
                    overlay.place()
                    overlay.window.alphaValue = 1
                } else if attempt < 8 {
                    self.revealWhenSettled(id, attempt: attempt + 1)
                } else {
                    overlay.window.close()
                    self.overlays[id] = nil
                }
            }
        }
    }

    /// macOS 27: shows a new label once it has stayed where it belongs, on its
    /// own Space (the window server takes it for one of the main display's), for
    /// a few frames.
    private func revealWhenPlaced(_ id: SkyLight.SpaceID, attempt: Int = 0, good: Int = 0) {
        guard let overlay = overlays[id] else { return }
        let wid = CGWindowID(overlay.window.windowNumber)
        let isPlaced = overlay.place(), isHome = SkyLight.spaces(forWindows: [wid]) == [id]
        if !isHome { SkyLight.moveWindow(wid, toSpace: id) }
        let good = isPlaced && isHome ? good + 1 : 0
        if good == 6 { overlay.window.alphaValue = 1 }
        // The window server may still move it a little later.
        guard good < 30 else { return }
        guard attempt < 300 else {
            if good < 6 { overlay.window.close(); overlays[id] = nil } // made anew at the next chance
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            MainActor.assumeIsolated {
                guard self?.overlays[id]?.window === overlay.window else { return }
                self?.revealWhenPlaced(id, attempt: attempt + 1, good: good)
            }
        }
    }

    /// Our window on a Space.
    func window(on id: SkyLight.SpaceID) -> CGWindowID? { overlays[id].map { CGWindowID($0.window.windowNumber) } }

    /// The Space went to another display: its label there is made anew.
    func moved(_ id: SkyLight.SpaceID) { overlays.removeValue(forKey: id)?.window.close() }

    var slidingLabels: [MissionControlSlide.Label] {
        overlays.compactMap { id, overlay in
            guard let view = overlay.window.contentView?.subviews.first else { return nil }
            return .init(space: id, view: view, screen: overlay.screen)
        }
    }

    /// The Space was moved to another display (dragged there in Mission Control,
    /// or its own was disconnected), and its label wasn't: it needs a new one.
    func isAway(_ frame: CGRect, from space: SpaceInfo) -> Bool {
        guard let screen = screen(forDisplay: space.displayUUID) else { return false }
        return !screen.frame.contains(NSPoint(x: frame.midX, y: frame.midY))
    }

    /// Screens changed: rebuild so labels match new geometry.
    func reset() { removeAll() }

    private func removeAll() {
        overlays.values.forEach { $0.window.close() }
        overlays.removeAll()
    }

    /// Never let a label be seen on another Space: if macOS pulls it onto the
    /// active Space, hide it, move it back and reveal it once settled.
    private func guardDrift(_ window: NSWindow, space id: SkyLight.SpaceID) {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, window.occlusionState.contains(.visible),
                      self.overlays[id]?.window === window else { return }
                let wid = CGWindowID(window.windowNumber)
                let owners = SkyLight.spaces(forWindows: [wid])
                guard !owners.isEmpty, owners != [id] else { return }
                window.alphaValue = 0
                SkyLight.moveWindow(wid, toSpace: id)
                NSLog("AltSpaces: desktop label for Space \(id) showed on \(owners); hidden and moved back")
                self.revealWhenSettled(id)
            }
        }
    }

    private func makeOverlay(on screen: NSScreen, name: String, space id: SkyLight.SpaceID, visible: Bool = true,
                             fullscreen: Bool = false) -> Overlay {
        let model = DesktopLabelModel(name: name)
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = level
        // Owned by this Space only, so it moves with the Space during a switch.
        // A fullscreen app's Space only takes auxiliary windows.
        window.collectionBehavior = [.stationary, .ignoresCycle, fullscreen ? .fullScreenAuxiliary : .fullScreenNone]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: DesktopLabelView(model: model))
        host.sizingOptions = [] // never let SwiftUI resize the window
        host.frame = NSRect(origin: .zero, size: screen.frame.size)
        // In a plain container, so Mission Control's swipe can move the text
        // inside the window (MissionControlSlide).
        let container = NSView(frame: host.frame)
        container.addSubview(host)
        window.contentView = container
        window.setFrame(screen.frame.offsetBy(dx: Self.away, dy: 0), display: false)
        window.alphaValue = visible && Self.away == 0 ? 1 : 0 // hidden until moved to its Space
        window.orderFront(nil)
        SpaceLabelWindow.bind(window)
        guardDrift(window, space: id)
        return Overlay(window: window, model: model, screen: screen)
    }

    func screen(forDisplay displayUUID: String) -> NSScreen? {
        // "Main": all displays share their Spaces (System Settings › Desktop & Dock).
        if NSScreen.screens.count == 1 || displayUUID == "Main" { return NSScreen.screens.first }
        return NSScreen.screens.first { Displays.screen($0, is: displayUUID) }
    }
}

@MainActor
final class DesktopLabelModel: ObservableObject {
    @Published var name: String
    @Published var style: SpaceStyle?
    init(name: String) { self.name = name }
}

/// The giant name on the desktop, styled from Settings (color, opacity, size,
/// weight, position, shadow). SF Pro, scales down to fit long names.
struct DesktopLabelView: View {
    @ObservedObject var model: DesktopLabelModel
    @ObservedObject var settings = SettingsStore.shared

    var body: some View {
        SpaceNameText(name: model.name, sizeFraction: settings.desktopSize,
                      opacity: settings.desktopOpacity, weight: settings.desktopWeight.fontWeight,
                      position: settings.desktopPosition, style: model.style, settings: settings)
    }
}
