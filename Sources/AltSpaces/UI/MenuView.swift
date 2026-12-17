import SwiftUI

/// The popover shown from the menu bar item.
struct MenuView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var monitor: SpaceMonitor
    @EnvironmentObject var store: SpaceStore
    @EnvironmentObject var updater: Updater
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @State private var hoveredSpace: SkyLight.SpaceID?


    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !SkyLight.isAvailable {
                Label("Spaces API unavailable on this macOS version", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }

            section("Spaces") {
                ForEach(displays, id: \.number) { display in
                    if numberStyle == .headers {
                        Text("Display \(display.number)")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.top, display.number == displays.first?.number ? 0 : 4)
                    }
                    ForEach(display.spaces) { space in
                        spaceRow(space)
                    }
                }
            }

            Divider()

            Toggle("Show Space name on desktop", isOn: $settings.showDesktopLabel)
                .toggleStyle(.checkbox)
            Toggle("Flash Space name when switching", isOn: $settings.showFlash)
                .toggleStyle(.checkbox)

            if !state.accessibilityTrusted {
                Button("Grant Accessibility access…") { Accessibility.requestIfNeeded() }
                    .help("Needed for the names in Mission Control, the Space Switcher, and adding or closing Spaces")
            }
            if updater.isEnabled {
                Button("Check for Updates…") {
                    dismiss()
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
            }
            HStack {
                Button("Refresh") { state.refresh() }
                Button("Settings…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                    // Once the Settings window is there.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { dismiss() }
                }
                .keyboardShortcut(",", modifiers: .command)
                Spacer()
                Button("Quit AltSpaces") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { state.refresh() }
        // The menu window is reused, so onAppear only fires once: refresh the
        // Spaces every time the menu opens.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, !window.styleMask.contains(.titled) else { return }
            state.refresh()
        }
    }

    // MARK: - Displays

    /// How the list shows which display a Space is on.
    private enum DisplayNumberStyle {
        case headers // a small "Display 1" above each display's Spaces
        case badge   // the number in a small rounded square
        case dot     // "1 · claude"
        case caption // "Display 1" at the right
    }
    private static let displayNumberStyle = DisplayNumberStyle.headers
    private var numberStyle: DisplayNumberStyle? { settings.menuShowsNumbers ? Self.displayNumberStyle : nil }

    /// The listed Spaces, by display.
    private var displays: [(number: Int, spaces: [SpaceInfo])] {
        let listed = monitor.spaces.filter { $0.kind == .desktop || (settings.menuIncludesFullscreen && $0.kind == .fullscreen) }
        return Dictionary(grouping: listed, by: \.displayNumber).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: - Rows

    @ViewBuilder
    private func spaceRow(_ space: SpaceInfo) -> some View {
        do {
            HStack {
                Image(systemName: space.isCurrent ? "circle.fill" : "circle")
                    .font(.system(size: 8))
                    .foregroundStyle(space.isCurrent ? Color.accentColor : .secondary)
                if numberStyle == .badge {
                    Text("\(space.displayNumber)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 16, height: 14)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                } else if numberStyle == .dot {
                    Text("\(space.displayNumber) ·").monospacedDigit().foregroundStyle(.secondary)
                }
                Text(store.displayName(for: space))
                    .font((store.style(for: space) ?? SpaceStyle()).font(size: 13, weight: space.isCurrent ? .semibold : .regular))
                if let c = store.style(for: space)?.nsColor {
                    Circle().fill(Color(nsColor: c)).overlay(Circle().strokeBorder(.separator)).frame(width: 8, height: 8)
                }
                Spacer()
                if numberStyle == .caption {
                    Text("Display \(space.displayNumber)").foregroundStyle(.tertiary).font(.caption)
                }
                closeButton(space)
                // Fullscreen apps have no hotkey, but keep the columns lined up.
                Text(space.kind == .desktop ? "⌃\(space.index)" : "").foregroundStyle(.tertiary).font(.caption)
                    .frame(minWidth: 22, alignment: .trailing)
                Button {
                    SpaceStyleEditorWindow.show(for: space, store: store)
                } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Edit name, font and color")
            }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hoveredSpace = space.id } else if hoveredSpace == space.id { hoveredSpace = nil }
            }
            .onTapGesture {
                dismiss() // close the menu first so the shortcut reaches the system
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { monitor.switchTo(space) }
            }
        }
    }

    /// Shows while the pointer is over the row, like Mission Control's. It
    /// always takes its place, so nothing moves.
    private func closeButton(_ space: SpaceInfo) -> some View {
        let shown = hoveredSpace == space.id && state.provisioner.canClose(space)
        return Button {
            dismiss()
            Task {
                guard let problem = await state.provisioner.close(space) else { return }
                let alert = NSAlert()
                alert.messageText = "Couldn't close “\(store.displayName(for: space))”"
                alert.informativeText = problem
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
        .buttonStyle(.borderless)
        .help(space.kind == .fullscreen ? "Exit fullscreen" : "Close this desktop. Its windows move to another one.")
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!state.provisioner.canClose(space))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }
}
