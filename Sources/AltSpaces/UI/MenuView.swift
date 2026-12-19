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
                    if settings.menuShowsNumbers {
                        Text("Display \(display.number)")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.top, display.number == displays.first?.number ? 0 : 4)
                    }
                    ForEach(display.spaces) { space in
                        spaceRow(space)
                    }
                }
                CreateDefaultSpacesButton(provisioner: state.provisioner) { dismiss() }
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

    /// The listed Spaces, by display.
    private var displays: [(number: Int, spaces: [SpaceInfo])] {
        let listed = monitor.spaces.filter { $0.kind == .desktop || (settings.menuIncludesFullscreen && $0.kind == .fullscreen) }
        return Dictionary(grouping: listed, by: \.displayNumber).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: - Rows

    private func spaceRow(_ space: SpaceInfo) -> some View {
        HStack {
            Image(systemName: space.isCurrent ? "circle.fill" : "circle")
                .font(.system(size: 8))
                .foregroundStyle(space.isCurrent ? Color.accentColor : .secondary)
            Text(store.displayName(for: space))
                .font((store.style(for: space) ?? SpaceStyle()).font(size: 13, weight: space.isCurrent ? .semibold : .regular))
            StyleDots(style: store.style(for: space), size: 8)
            Spacer()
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

/// Adds and names the Spaces from Settings › Spaces, like Create Spaces Now there.
private struct CreateDefaultSpacesButton: View {
    @ObservedObject var provisioner: SpaceProvisioner
    @ObservedObject private var settings = SettingsStore.shared
    let closeMenu: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Create Default Spaces") {
                    closeMenu() // it works through Mission Control
                    Task { await provisioner.run() }
                }
                .disabled(provisioner.isRunning || settings.defaultSpaces.isEmpty)
                .help(settings.defaultSpaces.isEmpty ? "Add some in Settings › Spaces" : "Adds and names the Spaces listed in Settings › Spaces")
                if provisioner.isRunning { ProgressView().controlSize(.small) }
            }
            // The menu closes while it runs: the outcome is here when it opens again.
            if !provisioner.isRunning, !provisioner.status.isEmpty {
                Text(provisioner.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }
}
