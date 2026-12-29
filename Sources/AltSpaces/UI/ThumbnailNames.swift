import AppKit
import SwiftUI
import os

/// Puts the names into Mission Control's thumbnails on macOS 27.
///
/// WindowManager draws each thumbnail from the windows on that Space, live. So
/// every Space gets a window with its name, and the name is part of the
/// thumbnail: there from the first frame, wherever the thumbnail goes. It is
/// drawn where the window *is*, whatever transform the window is shown with
/// (measured on macOS 27.3.1). So the windows are shown far off all screens:
/// never on the desktop itself, only in the thumbnails.
///
/// A thumbnail leaves out app windows that are covered entirely, even by a clear
/// window. Where that would happen, a name is cut in two, with a gap that such a
/// window shows through. Only there: the more windows, the more often some of
/// them turn up in the thumbnail a few frames late (measured: 4 or more did in
/// half of all openings, one never).
@MainActor
final class ThumbnailNames {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "thumbnailnames")
    /// In front of the names on the desktop and on arrival, which would cover it:
    /// it would be missing until those step back (see SpaceSwitchHUD.isBehindApps).
    private static let level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 5)
    private static let away = CGAffineTransform(translationX: 100_000, y: 0)

    /// All that decides what a Space's windows look like.
    struct Look: Equatable {
        var name: String
        var style: SpaceStyle?
        var screen: CGRect
        var isFullscreen = false
        var size: Double
        var weight: SettingsStore.LabelWeight
        var position: Double
        var hasShadow: Bool
        var color: [Double]?
    }

    /// A Space's windows.
    @MainActor private final class Strips {
        var look: Look
        var layout: Layout
        let display: String
        let windows: [NSWindow]
        let layers: [CALayer]
        let ids: [CGWindowID]
        /// Where they were made.
        let frames: [CGRect]
        /// In place of some that macOS had moved.
        var isRemade = false
        init(look: Look, layout: Layout, display: String, windows: [NSWindow], layers: [CALayer]) {
            (self.look, self.layout, self.display, self.windows, self.layers) = (look, layout, display, windows, layers)
            ids = windows.map { CGWindowID($0.windowNumber) }
            frames = windows.map(\.frame)
        }
    }

    var screenForDisplay: (String) -> NSScreen? = { _ in nil }
    var spaces: () -> [SpaceInfo] = { [] }
    var name: (SpaceInfo) -> (String, SpaceStyle?) = { _ in ("", nil) }
    var displayOfSpace: (SkyLight.SpaceID) -> String? = { SkyLight.display(ofSpace: $0) }

    var isMissionControlOpen: () -> Bool = { false }
    /// Whether there are names in Mission Control at all.
    var isOn: () -> Bool = { SettingsStore.shared.showInMissionControl }
    /// All windows, as CGWindowListCopyWindowInfo has them.
    var listWindows: () -> [[String: Any]] = {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private var strips: [SkyLight.SpaceID: Strips] = [:]
    /// Ready for the next desktop, per display: making windows takes longer than
    /// Mission Control does to show it.
    private var spares: [String: Strips] = [:]
    private var isStarted = false

    func start() {
        guard MissionControlTree.isInWindowManager, !isStarted else { return }
        isStarted = true
        SkyLight.onDesktopEvent { [weak self] id, isNew in
            guard let self else { return }
            guard !isNew else { self.added(id); return }
            self.closed(id)
        }
        update()
        watchWindows()
    }

    /// A Space is gone.
    func closed(_ id: SkyLight.SpaceID) {
        moving[id] = nil
        removed(id)
        // The desktops after it are numbered anew, with their titles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { MainActor.assumeIsolated { self.update() } }
    }

    // MARK: Keeping up

    private func look(name: String, style: SpaceStyle?, screen: NSScreen, isFullscreen: Bool = false) -> Look {
        let s = SettingsStore.shared
        return Look(name: name, style: style, screen: screen.frame, isFullscreen: isFullscreen, size: s.desktopSize,
                    weight: s.desktopWeight, position: s.desktopPosition.yFraction, hasShadow: s.textShadow, color: s.labelColor)
    }

    private static func isNamed(_ space: SpaceInfo) -> Bool {
        let s = SettingsStore.shared
        return s.showInMissionControl && (space.kind == .desktop || (space.kind == .fullscreen && s.showFullscreenInMissionControl))
    }

    /// Spaces, names, settings or screens may have changed.
    func update() {
        guard isStarted else { return }
        catchUp()
        let all = spaces()
        guard !all.isEmpty else { return }
        let named = all.filter(Self.isNamed)
        let live = Set(named.map(\.id))
        for id in strips.keys where !live.contains(id) { removed(id) }
        for space in named {
            guard isUpToDate(space) else { continue }
            guard let screen = screenForDisplay(space.displayUUID) else { continue }
            let (name, style) = name(space)
            show(look(name: name, style: style, screen: screen, isFullscreen: space.kind == .fullscreen), on: space)
        }
        restock(all)
    }

    private func show(_ look: Look, on space: SpaceInfo) {
        if let old = strips[space.id] {
            if old.look == look, old.display == space.displayUUID { settle(space.id); return }
            if redraw(old, look, on: space.id) { settle(space.id); return }
        }
        put(make(look, display: space.displayUUID, on: space.id), on: space.id)
    }

    private func replace(_ old: Strips, on id: SkyLight.SpaceID) { put(make(old.look, display: old.display, on: id), on: id) }

    private func put(_ new: Strips?, on id: SkyLight.SpaceID) {
        guard let new else { return }
        let old = strips[id]
        strips[id] = new
        SkyLight.moveWindows(new.ids, toSpace: id)
        settle(id)
        old.map(discard)
    }

    /// Which windows are to be looked at again, by Space.
    struct Settling {
        private var due: [SkyLight.SpaceID: [CGWindowID]] = [:]
        /// False if they are due already.
        mutating func begin(_ windows: [CGWindowID], on space: SkyLight.SpaceID) -> Bool {
            guard due[space] != windows else { return false }
            due[space] = windows
            return true
        }
        /// Not once others have taken their place.
        func isDue(_ windows: [CGWindowID], on space: SkyLight.SpaceID) -> Bool { due[space] == windows }
        mutating func end(_ windows: [CGWindowID], on space: SkyLight.SpaceID) { if due[space] == windows { due[space] = nil } }
    }
    private var settling = Settling()

    /// The window server may put new windows back on the active Space.
    private func settle(_ id: SkyLight.SpaceID) {
        func check() {
            guard let set = strips[id] else { return }
            // Each on its own: together the server only gives the union.
            for window in set.ids where SkyLight.spaces(forWindows: [window]) != [id] {
                SkyLight.moveWindows([window], toSpace: id)
            }
        }
        check()
        guard let windows = strips[id]?.ids, settling.begin(windows, on: id) else { return }
        for (delay, isLast) in [(0.1, false), (0.4, true)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                MainActor.assumeIsolated {
                    guard settling.isDue(windows, on: id) else { return }
                    check()
                    // macOS may move the windows of a Space that changes display.
                    if let set = strips[id], !set.isRemade, set.windows.map(\.frame) != set.frames {
                        Self.log.notice("name of Space \(id) was moved by macOS: made anew")
                        replace(set, on: id)
                        strips[id]?.isRemade = true
                    }
                    if isLast { settling.end(windows, on: id) }
                }
            }
        }
    }

    private func discard(_ set: Strips) { set.windows.forEach { $0.orderOut(nil); $0.close() } }

    /// Our windows on a Space.
    func windows(on id: SkyLight.SpaceID) -> [CGWindowID] { strips[id]?.ids ?? [] }

    /// Spaces that went to another display, and which, until they are listed there.
    private var moving: [SkyLight.SpaceID: String] = [:]

    /// The Space went to another display: its name as it was is no use there, and
    /// "Desktop 4" may be "Desktop 1" now. No name is better than a wrong one, so
    /// it gets the new one as soon as the new order is known.
    func moved(_ id: SkyLight.SpaceID) {
        guard isStarted, let display = displayOfSpace(id) else { return }
        let old = strips[id]?.look.screen
        removed(id)
        // Its app windows went along. (They are read anew once Mission Control has closed.)
        if let old, let new = screenForDisplay(display)?.frame {
            windows[id] = windows[id]?.map { $0.offsetBy(dx: new.minX - old.minX, dy: old.maxY - new.maxY) }
        }
        moving[id] = display
        nameMoved(id, to: display, since: CACurrentMediaTime())
    }

    /// False while the list has a Space where it was before it moved.
    private func isUpToDate(_ space: SpaceInfo) -> Bool {
        guard let display = moving[space.id] else { return true }
        // It may have gone elsewhere since, and nobody noticed.
        guard display == space.displayUUID || displayOfSpace(space.id) == space.displayUUID else { return false }
        moving[space.id] = nil
        return true
    }

    private func nameMoved(_ id: SkyLight.SpaceID, to display: String, since began: CFTimeInterval) {
        guard moving[id] == display else { return } // moved on
        let isListed = spaces().contains { $0.id == id && $0.displayUUID == display }, waited = CACurrentMediaTime() - began
        guard isListed else {
            // The list is late. Once Mission Control has closed, the next update does.
            guard waited < 0.5 || isMissionControlOpen() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (waited < 0.5 ? 0.004 : 0.1)) { [weak self] in
                MainActor.assumeIsolated { self?.nameMoved(id, to: display, since: began) }
            }
            return
        }
        update()
        CATransaction.flush()
        Self.log.notice("Space \(id) named for its new display \((CACurrentMediaTime() - began) * 1000, privacy: .public) ms after it was noticed, \(SpaceMoves.sinceRelease, privacy: .public) ms after the button")
    }

    private func removed(_ id: SkyLight.SpaceID) {
        guard let set = strips.removeValue(forKey: id) else { return }
        discard(set)
    }

    // MARK: Small windows

    /// The app windows on every Space, from front to back (global, from the top left).
    private var windows: [SkyLight.SpaceID: [CGRect]] = [:]
    private var observers: [Any] = []
    private var isCheckDue = false

    /// Windows come, go and move. Not looked at while Mission Control is open, as
    /// that would change the names in it.
    private func watchWindows() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didUnhideApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkSoon() }
            })
        }
        // Moved or resized; whatever else there is, now and then.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in self?.checkSoon() }) {
            observers.append(monitor)
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkSoon() } }
        timer.tolerance = 3
        observers.append(timer)
    }

    /// Once things have calmed down.
    func checkSoon() {
        guard isStarted, !isCheckDue else { return }
        isCheckDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isCheckDue = false
                guard self.isOn() else { self.isUpToDate = false; return }
                guard !self.isMissionControlOpen() else { return }
                self.readWindows()
                for (id, set) in self.strips where self.cut(set.layout, set.look, on: id) != set.layout {
                    Self.log.notice("windows of Space \(id) changed: cut anew")
                    self.replace(set, on: id)
                }
            }
        }
    }

    /// Nobody looks at the windows while names are off.
    private var isUpToDate = false

    /// Names were turned on: they are cut by the windows there are now.
    private func catchUp() {
        guard isOn() else { isUpToDate = false; return }
        if !isUpToDate { readWindows() }
    }

    private func readWindows() {
        isUpToDate = true
        // Not our labels: they are elsewhere than the list says (see
        // DesktopLabelController.away), or behind app windows in Mission Control.
        let own = Set(NSApplication.shared.windows.filter { $0.ignoresMouseEvents && $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
        windows = [:]
        for info in listWindows() {
            guard let layer = info[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),
                  info[kCGWindowAlpha as String] as? Double ?? 0 > 0.01,
                  let id = info[kCGWindowNumber as String] as? CGWindowID, !own.contains(id),
                  let bounds = info[kCGWindowBounds as String], let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary),
                  frame.width >= 20, frame.height >= 20 else { continue }
            for space in SkyLight.spaces(forWindows: [id]) { windows[space, default: []].append(frame) }
        }
    }

    // MARK: New desktops

    private func added(_ id: SkyLight.SpaceID, attempt: Int = 0) {
        guard isOn() else { return }
        let began = CACurrentMediaTime()
        catchUp()
        // First of all: Mission Control may look what's on it any moment, and
        // fades in what comes later.
        if attempt == 0, let display = SkyLight.display(ofSpace: id), let spare = spares.removeValue(forKey: display) {
            SkyLight.moveWindows(spare.ids, toSpace: id)
            strips[id] = spare
        }
        let all = spaces()
        guard let space = all.first(where: { $0.id == id }) else {
            // Not listed yet.
            guard attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in
                MainActor.assumeIsolated { self?.added(id, attempt: attempt + 1) }
            }
            return
        }
        guard Self.isNamed(space), let screen = screenForDisplay(space.displayUUID) else { return }
        let (name, style) = name(space)
        show(look(name: name, style: style, screen: screen), on: space)
        CATransaction.flush()
        Self.log.notice("desktop \(id) named after \((CACurrentMediaTime() - began) * 1000, privacy: .public) ms, attempt \(attempt)")
        // The numbers of the desktops after it change, and the next may follow at once.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.update() } }
    }

    /// Has windows ready for one more desktop on every display.
    private func restock(_ all: [SpaceInfo]) {
        guard SettingsStore.shared.showInMissionControl else {
            spares.values.forEach(discard)
            spares = [:]
            return
        }
        let displays = Set(all.map(\.displayUUID))
        for display in Array(spares.keys) where !displays.contains(display) { spares.removeValue(forKey: display).map(discard) }
        for display in displays {
            guard let screen = screenForDisplay(display) else { continue }
            // Its name if none of them gets one of its own.
            let last = all.filter { $0.displayUUID == display }.map(\.index).max() ?? 0
            let wanted = look(name: "Desktop \(last + 1)", style: nil, screen: screen)
            if let spare = spares[display] {
                if spare.look == wanted || redraw(spare, wanted, on: nil) { continue }
                discard(spare)
            }
            spares[display] = make(wanted, display: display, on: nil)
        }
    }

    // MARK: The windows

    /// Where a name goes and how it is cut up. Mission Control rounds each
    /// window in a thumbnail to whole points, so all edges are at whole points of
    /// the thumbnail; between the strips is a gap of one point of the display.
    struct Layout: Equatable {
        /// Points of the display in one of the thumbnail, which is 90 high.
        let unit: CGFloat
        /// The name's place, in points of the thumbnail.
        let band: CGRect
        /// The rows it is cut at, in points of the thumbnail from its top.
        private(set) var cuts: [Int] = []

        /// `text`: the size of the name in the thumbnail.
        init(screen: CGSize, text: CGSize, position: CGFloat) {
            unit = screen.height / MissionControlTree.pictureHeight
            let picture = CGSize(width: screen.width / unit, height: MissionControlTree.pictureHeight)
            let height = (text.height + 4).rounded(.up)
            let half = min((text.width / 2 + 3).rounded(.up), (picture.width / 2).rounded(.down))
            band = CGRect(x: (picture.width / 2).rounded() - half, y: (picture.height * position - height / 2).rounded(),
                          width: 2 * half, height: height)
        }

        /// The rows between the cuts.
        var parts: [Range<Int>] {
            let edges = [0] + cuts + [Int(band.height)]
            return zip(edges, edges.dropFirst()).map { $0..<$1 }
        }

        /// The strips, from the top left of the display.
        var strips: [CGRect] {
            let x0 = (band.minX * unit).rounded(), x1 = (band.maxX * unit).rounded()
            return parts.map { CGRect(x: x0, y: edge($0.lowerBound), width: x1 - x0, height: edge($0.upperBound) - 1 - edge($0.lowerBound)) }
        }

        private func edge(_ row: Int) -> CGFloat { ((band.minY + CGFloat(row)) * unit).rounded(.up) }

        /// Cuts it so that it covers none of `windows` (from the front to the
        /// back, from the top left of the display) that can be seen now.
        mutating func cut(for windows: [CGRect]) {
            cuts = []
            let whole = strips[0]
            for (i, window) in windows.enumerated() where whole.intersects(window) {
                let seen = Self.pieces(of: window, without: windows[..<i])
                guard !seen.isEmpty, seen.allSatisfy(whole.contains) else { continue }
                func shows(_ row: Int) -> Bool { seen.contains { $0.minY <= edge(row) - 1 && $0.maxY >= edge(row) } }
                guard !cuts.contains(where: shows), let piece = seen.max(by: { $0.height < $1.height }) else { continue }
                // As near to its middle as can be. Less than a point of the
                // thumbnail may have no row in it, and is no loss.
                let rows = (1..<Int(band.height)).filter(shows)
                guard let row = rows.min(by: { abs(edge($0) - piece.midY) < abs(edge($1) - piece.midY) }) else { continue }
                cuts = (cuts + [row]).sorted()
            }
        }

        /// What's left of a rectangle without others.
        static func pieces(of rect: CGRect, without others: some Sequence<CGRect>) -> [CGRect] {
            var left = [rect]
            for other in others {
                left = left.flatMap { piece -> [CGRect] in
                    let hole = piece.intersection(other)
                    guard !hole.isEmpty else { return [piece] }
                    return [CGRect(x: piece.minX, y: piece.minY, width: piece.width, height: hole.minY - piece.minY),
                            CGRect(x: piece.minX, y: hole.maxY, width: piece.width, height: piece.maxY - hole.maxY),
                            CGRect(x: piece.minX, y: hole.minY, width: hole.minX - piece.minX, height: hole.height),
                            CGRect(x: hole.maxX, y: hole.minY, width: piece.maxX - hole.maxX, height: hole.height)]
                        .filter { $0.width > 0 && $0.height > 0 }
                }
                if left.isEmpty { break }
            }
            return left
        }
    }

    private func cut(_ layout: Layout, _ look: Look, on space: SkyLight.SpaceID?) -> Layout {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        var layout = layout
        layout.cut(for: (space.flatMap { windows[$0] } ?? []).map { $0.offsetBy(dx: -look.screen.minX, dy: look.screen.maxY - top) })
        return layout
    }

    /// The name on its band, sharp enough for any display.
    private func draw(_ look: Look, on space: SkyLight.SpaceID?) -> (Layout, CGImage)? {
        let height = MissionControlTree.pictureHeight, size = look.screen.size
        let picture = CGSize(width: size.width / size.height * height, height: height)
        let renderer = ImageRenderer(content: ThumbnailNameText(name: look.name, style: look.style, picture: picture))
        var result: (Layout, CGImage)?
        renderer.render { text, draw in
            let layout = cut(Layout(screen: size, text: text, position: look.position), look, on: space), scale: CGFloat = 4
            guard let context = CGContext(data: nil, width: Int(layout.band.width * scale), height: Int(layout.band.height * scale),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.scaleBy(x: scale, y: scale)
            // Exactly in the middle of the thumbnail, from the bottom left.
            context.translateBy(x: picture.width / 2 - layout.band.minX - text.width / 2,
                                y: layout.band.maxY - height * look.position - text.height / 2)
            draw(context)
            if let image = context.makeImage() { result = (layout, image) }
        }
        return result
    }

    /// False if it takes other windows.
    private func redraw(_ set: Strips, _ look: Look, on space: SkyLight.SpaceID?) -> Bool {
        guard set.look.screen == look.screen, set.look.isFullscreen == look.isFullscreen,
              let (layout, image) = draw(look, on: space), layout == set.layout else { return false }
        set.look = look
        withoutActions { set.layers.forEach { $0.contents = image } }
        return true
    }

    /// The windows for a name, on no Space yet.
    private func make(_ look: Look, display: String, on space: SkyLight.SpaceID?) -> Strips? {
        guard let (layout, image) = draw(look, on: space) else { return nil }
        var windows: [NSWindow] = [], layers: [CALayer] = []
        for (part, strip) in zip(layout.parts, layout.strips) {
            let frame = CGRect(x: look.screen.minX + strip.minX, y: look.screen.maxY - strip.maxY, width: strip.width, height: strip.height)
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.level = Self.level
            window.collectionBehavior = [.stationary, .ignoresCycle, look.isFullscreen ? .fullScreenAuxiliary : .fullScreenNone]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.isExcludedFromWindowsMenu = true
            let view = NSView(frame: CGRect(origin: .zero, size: frame.size)), layer = CALayer()
            view.wantsLayer = true
            view.setAccessibilityElement(false)
            withoutActions {
                layer.frame = view.bounds
                layer.contents = image
                layer.contentsRect = CGRect(x: 0, y: 1 - CGFloat(part.upperBound) / layout.band.height, width: 1,
                                            height: CGFloat(part.count) / layout.band.height)
                view.layer?.addSublayer(layer)
            }
            window.contentView = view
            let id = CGWindowID(window.windowNumber)
            window.alphaValue = 0 // until it is out of sight
            window.orderFrontRegardless()
            SkyLight.bindToSpace(id)
            guard SkyLight.setTransform(Self.away, ofWindow: id) else {
                windows.append(window)
                windows.forEach { $0.orderOut(nil); $0.close() }
                return nil
            }
            windows.append(window)
            layers.append(layer)
        }
        let set = Strips(look: look, layout: layout, display: display, windows: windows, layers: layers)
        SkyLight.hideWindows(set.ids)
        windows.forEach { $0.alphaValue = 1 }
        return set
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: Fullscreen Spaces

    /// Mission Control was opened from a fullscreen Space: its thumbnail is the
    /// Space itself for a while, and shows windows as they are shown. So once it
    /// has almost shrunk, the name is shown in it until the real thumbnail is there.
    func hide(on id: SkyLight.SpaceID) {
        guard let set = strips[id] else { return }
        SkyLight.setTransforms(set.ids.map { ($0, Self.away) })
    }

    /// What shows it, for when that moment comes. On any thread.
    func reveal(on id: SkyLight.SpaceID) -> @Sendable () -> Void {
        guard let set = strips[id] else { return {} }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        // Without a transform a window would be in the corner of the main display.
        let places = zip(set.windows, set.ids).map { window, id in
            (id, CGAffineTransform(translationX: -window.frame.minX, y: window.frame.maxY - top))
        }
        return { SkyLight.setTransforms(places) }
    }
}
