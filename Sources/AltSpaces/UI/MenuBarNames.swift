import AppKit
import Combine

/// With several displays, each menu bar shows its own display's Space.
///
/// macOS copies one status item to every menu bar, picture and all, but each
/// copy is a window of this app. So the item itself is left blank, just wide
/// enough for the longest name (see MenuBarLabel), and every copy gets a view
/// that draws the name for the display it is on.
///
/// The same view draws the colored bubble behind the name. With one name for
/// all, it sits behind the item and draws only that.
@MainActor
final class MenuBarNames {
    private let monitor: SpaceMonitor
    private let store: SpaceStore
    private var cancellables: Set<AnyCancellable> = []

    init(monitor: SpaceMonitor, store: SpaceStore) {
        self.monitor = monitor
        self.store = store
        ClickHighlight.tuck(when: { Self.bubbleCovers(NSEvent.mouseLocation) })
        monitor.$spaces.map { _ in }
            .merge(with: store.$profiles.map { _ in }, SettingsStore.shared.objectWillChange.map { _ in })
            .receive(on: RunLoop.main) // after the new values are stored
            .sink { [weak self] in self?.update() }
            .store(in: &cancellables)
        // Copies come and go, and swap displays, with the active menu bar.
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            center.publisher(for: name)
                .filter { ($0.object as? NSWindow).map(Self.isMenuBarCopy) ?? false }
                // Right away, so the new name goes out with the move: a moment
                // later, and the other display's would flash.
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
                .store(in: &cancellables)
        }
        center.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in }
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).map { _ in })
            .delay(for: .seconds(0.5), scheduler: RunLoop.main)
            .sink { [weak self] in self?.update() }
            .store(in: &cancellables)
    }

    /// The current Space of every display, or nil when one item says it all.
    static func perDisplay(_ spaces: [SpaceInfo]) -> [SpaceInfo]? {
        let current = spaces.filter(\.isCurrent)
        return current.count > 1 && SettingsStore.shared.menuBarStyle != .iconOnly ? current : nil
    }

    static func isMenuBarCopy(_ window: NSWindow) -> Bool {
        NSStringFromClass(type(of: window)).contains("NSStatusBarWindow")
    }

    private func update() {
        let current = Self.perDisplay(monitor.spaces)
        for window in NSApp.windows where Self.isMenuBarCopy(window) {
            guard let content = window.contentView else { continue }
            MenuBarToolTip.set(on: window)
            var old = content.subviews.first { $0 is NameView } as? NameView
            let display = Self.display(of: window) ?? ""
            let found = current?.first { $0.displayUUID.caseInsensitiveCompare(display) == .orderedSame }
            // Between displays: keep the name it has rather than show another's.
            if current != nil, found == nil, old?.text != nil { continue }
            let own = current == nil ? nil : found ?? monitor.current
            let space = own ?? (SettingsStore.shared.menuBarStyle == .iconOnly ? nil : monitor.current)
            let bubble = space.flatMap(store.menuBarBubble)
            let text = own.map { MenuBarLabel.text(for: $0, store: store) }
            if let view = old, (view.text == nil) != (text == nil) || (text == nil && bubble == nil) {
                view.removeFromSuperview()
                old = nil
            }
            guard text != nil || bubble != nil else { continue }
            let view = old ?? NameView(frame: content.bounds)
            if old == nil {
                view.autoresizingMask = [.width, .height]
                content.addSubview(view, positioned: text == nil ? .below : .above, relativeTo: nil)
            }
            view.text = text
            view.bubble = bubble
        }
    }

    /// The display whose menu bar the copy is for.
    private static func display(of window: NSWindow) -> String? {
        if MissionControlTree.isInWindowManager, let display = itemDisplay(of: window) { return display }
        return Displays.uuid(of: screen(of: window))
    }

    /// On macOS 27 there is a copy for every display and Space, and those for a
    /// menu bar that isn't in use lie outside all screens (measured on 27.3.1).
    /// But each belongs to a status item that knows its display. `displays`: the
    /// connected ones.
    static func itemDisplay(of window: NSObject, among displays: [String] = NSScreen.screens.compactMap(Displays.uuid(of:))) -> String? {
        func ask(_ object: NSObject, _ name: String) -> NSObject? {
            let selector = NSSelectorFromString(name)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue() as? NSObject
        }
        guard let display = ask(window, "statusItem").flatMap({ ask($0, "_displayIdentifier") }) as? String,
              displays.contains(where: { $0.caseInsensitiveCompare(display) == .orderedSame }) else { return nil }
        return display
    }

    /// Where the copy is by its frame: `window.screen` can lag behind a move.
    private static func screen(of window: NSWindow) -> NSScreen? {
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? window.screen
    }

    /// Whether the copy on the display with this point has a bubble.
    private static func bubbleCovers(_ point: NSPoint) -> Bool {
        let display = Displays.uuid(of: NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) })
        return NSApp.windows.contains { window in
            isMenuBarCopy(window) && self.display(of: window) == display
                && window.contentView?.subviews.contains { ($0 as? NameView)?.bubble != nil } ?? false
        }
    }

    /// Draws a name in the middle of the item, over its bubble; clicks go
    /// through to the item.
    private final class NameView: NSView {
        var text: NSAttributedString? {
            didSet { if text != oldValue { needsDisplay = true } }
        }
        var bubble: NSColor? {
            didSet { if bubble != oldValue { needsDisplay = true } }
        }
        /// Of the highlight macOS draws on a clicked item (measured on macOS 26).
        private static let bubbleHeight: CGFloat = 24
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            if let bubble {
                let height = min(Self.bubbleHeight, bounds.height)
                let rect = NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
                bubble.setFill()
                NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            }
            guard let text else { return }
            let size = text.size()
            text.draw(at: NSPoint(x: (bounds.width - ceil(size.width)) / 2, y: (bounds.height - ceil(size.height)) / 2))
        }
    }
}

/// The bubble macOS draws behind a clicked item reaches 2 pt past the item on
/// both sides, where we can't draw, so it would show around our own. AppKit
/// tells the menu bar how big to make it: with a bubble of ours, we have it
/// stay well inside.
@MainActor
private enum ClickHighlight {
    private typealias SetFrame = @convention(c) (AnyObject, Selector, CGRect, Int) -> Void
    private static var isInstalled = false

    /// `covered`: whether the clicked copy has a bubble of ours.
    static func tuck(when covered: @escaping @MainActor () -> Bool) {
        let selector = NSSelectorFromString("_setSelectedContentFrame:options:")
        guard !isInstalled, let item: AnyClass = NSClassFromString("NSSceneStatusItem"),
              let method = class_getInstanceMethod(item, selector) else { return }
        isInstalled = true
        let original = unsafeBitCast(method_getImplementation(method), to: SetFrame.self)
        let replacement: @convention(block) (AnyObject, CGRect, Int) -> Void = { item, frame, options in
            var frame = frame
            if frame.width > 20, frame.height > 12, Thread.isMainThread, MainActor.assumeIsolated({ covered() }) {
                frame = frame.insetBy(dx: 5, dy: 3)
            }
            original(item, selector, frame, options)
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}
