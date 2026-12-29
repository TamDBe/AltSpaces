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

            if let error = store.readError ?? store.writeError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                let groups = displays
                if !settings.menuShowsNumbers || groups.isEmpty {
                    Text("Spaces").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.number) { display in
                    if settings.menuShowsNumbers {
                        Text("Display \(display.number)")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.top, display.number == groups.first?.number ? 0 : 4)
                    }
                    ForEach(display.spaces) { space in
                        spaceRow(space)
                    }
                }
                CreateDefaultSpacesButton(provisioner: state.provisioner) { dismiss() }
            }

            Divider()

            Toggle("Show Desktop Label", isOn: $settings.showDesktopLabel)
                .toggleStyle(.checkbox)
            Toggle("Flash Name When Switching", isOn: $settings.showFlash)
                .toggleStyle(.checkbox)

            Divider()

            if !state.accessibilityTrusted {
                Button("Allow Access…") { Accessibility.explainIfNeeded() }
                    .help("Needed for the names in Mission Control, the Space Switcher, and adding or closing Spaces. Turn on AltSpaces in Privacy & Security → \(Accessibility.settingName).")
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
        let style = store.style(for: space) ?? SpaceStyle()
        let name = store.displayName(for: space)
        return HStack {
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    if Accessibility.isTrusted { monitor.switchTo(space) } else { Accessibility.explainIfNeeded() }
                }
            } label: {
                HStack {
                    Image(systemName: space.isCurrent ? "circle.fill" : "circle")
                        .font(.system(size: 8))
                        .foregroundStyle(space.isCurrent ? Color.accentColor : .secondary)
                    Text(name)
                        .font(style.font(size: 13, weight: space.isCurrent ? .semibold : .regular))
                    StyleDots(style: style, size: 8)
                    Spacer()
                    Text(SpaceSwitcher.desktopShortcutHint(for: space) ?? "")
                        .foregroundStyle(.tertiary)
                        .font(.caption)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Switch to \(name)")
            .accessibilityAddTraits(space.isCurrent ? .isSelected : [])
            closeButton(space)
            Button {
                SpaceStyleEditorWindow.show(for: space, store: store)
            } label: { Image(systemName: "pencil") }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit \(name)")
            .help("Edit name and style")
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hoveredSpace = space.id } else if hoveredSpace == space.id { hoveredSpace = nil }
        }
    }

    /// Shows while the pointer is over the row, like Mission Control's. It
    /// always takes its place, so nothing moves.
    private func closeButton(_ space: SpaceInfo) -> some View {
        let canClose = state.provisioner.canClose(space)
        let shown = hoveredSpace == space.id && canClose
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
        .help(space.kind == .fullscreen ? "Exit Full Screen" : "Close this desktop and move its windows to another desktop.")
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!canClose)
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
