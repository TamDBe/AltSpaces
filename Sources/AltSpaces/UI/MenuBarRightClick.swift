import AppKit

/// Makes a right-click (or Control-click) on the menu bar item do what a click
/// does. SwiftUI's `MenuBarExtra` only answers to plain left clicks, so this
/// catches the others first, on whichever display's copy of the item they land.
@MainActor
final class MenuBarRightClick {
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                  let window = event.window, MenuBarNames.isMenuBarCopy(window),
                  let button = window.contentView.flatMap({ Self.button(in: $0) }) else { return event }
            button.performClick(nil)
            return nil
        }
    }

    static func button(in view: NSView) -> NSStatusBarButton? {
        view as? NSStatusBarButton ?? view.subviews.lazy.compactMap { button(in: $0) }.first
    }
}
