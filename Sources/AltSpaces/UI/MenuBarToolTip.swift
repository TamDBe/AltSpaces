import AppKit

/// Shows the app's name when the pointer rests on the menu bar item.
///
/// A plain tooltip does that on the display you are working on. The copies on
/// other displays get no mouse events at all (measured on macOS 26), so there
/// this follows the pointer itself and shows a look-alike.
@MainActor
final class MenuBarToolTip {
    private static let text = "AltSpaces"
    private var monitors: [Any] = []
    private var pending: Task<Void, Never>?
    private var hovered: NSWindow?
    private lazy var panel = Self.makePanel()

    func start() {
        guard monitors.isEmpty else { return }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            },
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            },
        ].compactMap { $0 }
    }

    /// The plain tooltip, for a copy that has the real button.
    static func set(on window: NSWindow) {
        guard let button = window.contentView.flatMap({ MenuBarRightClick.button(in: $0) }) else { return }
        if button.toolTip != text { button.toolTip = text }
        window.allowsToolTipsWhenApplicationIsInactive = true
    }

    private func pointerMoved() {
        let point = NSEvent.mouseLocation
        let window = NSScreen.screens.count < 2 ? nil : NSApp.windows.first {
            MenuBarNames.isMenuBarCopy($0) && $0.isVisible && NSMouseInRect(point, $0.frame, false)
                && $0.contentView.flatMap { MenuBarRightClick.button(in: $0) } == nil
        }
        guard window !== hovered else { return }
        hide()
        hovered = window
        guard window != nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.show()
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    /// Until the pointer comes back to the item.
    private func hide() {
        pending?.cancel()
        pending = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    private func show() {
        let point = NSEvent.mouseLocation
        // It may have become the active display's copy, or gone.
        guard let hovered, hovered.isVisible, NSMouseInRect(point, hovered.frame, false),
              let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else { return }
        let size = panel.frame.size
        // Where macOS puts it: under the pointer, its left edge at the tip.
        panel.setFrameOrigin(NSPoint(x: min(point.x, screen.frame.maxX - size.width), y: point.y - 19 - size.height))
        panel.orderFrontRegardless()
    }

    private static func makePanel() -> NSPanel {
        let label = NSTextField(labelWithString: text)
        label.font = .toolTipsFont(ofSize: 0)
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 8, height: label.frame.height + 4)
        label.setFrameOrigin(NSPoint(x: 4, y: 2))
        let back = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        back.material = .toolTip
        back.state = .active
        back.addSubview(label)
        let panel = NSPanel(contentRect: back.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.contentView = back
        panel.level = NSWindow.Level(rawValue: 103) // of tooltips over the menu bar
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return panel
    }
}
