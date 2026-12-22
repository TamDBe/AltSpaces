import AppKit
import SwiftUI

/// The menu bar item: the current Space's name, styled from Settings.
struct MenuBarLabel: View {
    @EnvironmentObject var monitor: SpaceMonitor
    @EnvironmentObject var store: SpaceStore
    @ObservedObject var settings = SettingsStore.shared

    var body: some View {
        if let all = MenuBarNames.perDisplay(monitor.spaces) {
            // Every display draws its own name over this (see MenuBarNames).
            let sizes = all.map { Self.text(for: $0, store: store).size() }
            let size = NSSize(width: ceil(sizes.map(\.width).max() ?? 0), height: ceil(sizes.map(\.height).max() ?? 0))
            Image(nsImage: NSImage(size: size, flipped: false) { _ in true })
                .accessibilityLabel(all.map { store.displayName(for: $0) }.joined(separator: ", "))
        } else if let current = monitor.current, settings.menuBarStyle != .iconOnly {
            let usesSystemColor = store.style(for: current)?.nsColor == nil && settings.labelColor == nil && store.menuBarBubble(for: current) == nil
            Image(nsImage: Self.image(Self.text(for: current, store: store), isTemplate: usesSystemColor))
        } else {
            Image(nsImage: MenuBarIcon.image)
        }
    }

    private static func title(for space: SpaceInfo, store: SpaceStore) -> String {
        let name = store.displayName(for: space)
        switch SettingsStore.shared.menuBarStyle {
        case .numberAndName where space.kind == .desktop: return "\(space.index) · \(name)"
        default: return name
        }
    }

    /// The name in its menu bar font and color.
    static func text(for space: SpaceInfo, store: SpaceStore) -> NSAttributedString {
        let settings = SettingsStore.shared
        let style = store.style(for: space)
        return NSAttributedString(string: title(for: space, store: store), attributes: [
            .font: (style ?? SpaceStyle()).nsFont(base: NSFont.menuBarFont(ofSize: 0)),
            .foregroundColor: style?.nsColor ?? settings.labelColor.flatMap(SpaceStyle.nsColor) ?? (store.menuBarBubble(for: space) == nil ? .labelColor : .white),
        ])
    }

    private static func image(_ string: NSAttributedString, isTemplate: Bool) -> NSImage {
        let size = string.size()
        let image = NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { _ in
            string.draw(at: .zero)
            return true
        }
        image.isTemplate = isTemplate
        return image
    }
}
