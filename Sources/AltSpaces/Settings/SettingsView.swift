import ServiceManagement
import SwiftUI

/// The Settings window, one tab for each part of AltSpaces.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab().tabItem { Label("General", systemImage: "gearshape") }
            SwitcherSettingsTab().tabItem { Label("Switcher", systemImage: "command") }
            SpacesSettingsTab().tabItem { Label("Spaces", systemImage: "rectangle.split.3x1") }
            LabelsSettingsTab().tabItem { Label("Labels", systemImage: "textformat.size") }
        }
        .frame(width: 530, height: 610)
    }
}

// MARK: - General

struct GeneralSettingsTab: View {
    @EnvironmentObject var settings: SettingsStore
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section {
                LaunchAtLoginRow()
            }

            Section("Menu Bar") {
                Picker("Show", selection: $settings.menuBarStyle) {
                    ForEach(SettingsStore.MenuBarStyle.allCases) { Text($0.title).tag($0) }
                }
                LabeledContent("Background") {
                    SystemColorWell(color: $settings.bubbleColor, allowsNone: true)
                }
                .help("For none, pick the square with the red slash.")
            }

            Section("Menu") {
                Toggle("Include fullscreen apps", isOn: $settings.menuIncludesFullscreen)
                Toggle("Group by display", isOn: $settings.menuShowsNumbers)
                    .help("Display 1 is your main display, the others count from left to right.")
                Toggle("Name fullscreen Spaces after their app", isOn: $settings.nameFullscreenAfterApp)
                    .help("Such as \"Safari | Notes\", unless you named the Space yourself.")
            }

            Section {
                LabeledContent("Version", value: Self.version)
                LabeledContent("Settings") {
                    Button("Reset All…") { confirmReset = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { settings.restoreAll() }
        } message: {
            Text("Space names, styles and the default Spaces list are kept.")
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}

/// Launch at login through SMAppService, with its current status.
struct LaunchAtLoginRow: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Launch at login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: { setEnabled($0) }
            ))
            if status == .requiresApproval {
                HStack {
                    Text("Allow AltSpaces in Login Items.")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        .controlSize(.small)
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
    }

    private func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = "Couldn't change the login item: \(error.localizedDescription)"
        }
        status = SMAppService.mainApp.status
    }
}

// MARK: - Switcher

struct SwitcherSettingsTab: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("Space Switcher", isOn: $settings.spaceSwitcherEnabled)
                Picker("Shortcut", selection: $settings.spaceSwitcherShortcut) {
                    ForEach(SpaceSwitcherController.Shortcut.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!settings.spaceSwitcherEnabled)
            } footer: {
                let shortcut = settings.spaceSwitcherShortcut
                Text("Hold \(shortcut.modifierTitle) and press \(shortcut.keyTitle) again to cycle. Use ← to go back or 1–9 to jump. Release to switch. Press Esc to cancel.")
            }

            Section {
                Toggle("Show Space names in Mission Control", isOn: $settings.showInMissionControl)
                Toggle("Show full-screen app names", isOn: $settings.showFullscreenInMissionControl)
                    .disabled(!settings.showInMissionControl)
            } footer: {
                Footnote("Needs access in Privacy & Security → \(Accessibility.settingName), as does the Space Switcher.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Spaces

struct SpacesSettingsTab: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var provisioner: SpaceProvisioner

    var body: some View {
        Form {
            Section {
                DefaultSpacesList()
                HStack {
                    Button("Create Spaces Now") { Task { await provisioner.run() } }
                        .disabled(provisioner.isRunning || settings.defaultSpaces.isEmpty)
                    if provisioner.isRunning { ProgressView().controlSize(.small) }
                    Spacer()
                }
                if !provisioner.status.isEmpty {
                    Footnote(provisioner.status)
                }
            } header: {
                Text("Default Spaces")
            } footer: {
                Footnote("Each display's desktops take its names in order. Drag to reorder, double-click to change the font or color. Missing desktops are added through Mission Control; none are ever removed.")
            }

            Section {
                Toggle("Create missing Spaces at launch", isOn: $settings.createSpacesAtLaunch)
                Toggle("Replace existing names and styles", isOn: $settings.overwriteNames)
            } footer: {
                Footnote("Turn on Launch at login in General to set up Spaces when you sign in.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Labels

struct LabelsSettingsTab: View {
    @EnvironmentObject var settings: SettingsStore
    private typealias D = SettingsStore.Defaults
    private enum Pane { case visibility, appearance }
    @State private var pane = Pane.visibility

    var body: some View {
        VStack(spacing: 0) {
            Picker("Label settings", selection: $pane) {
                Text("Visibility").tag(Pane.visibility)
                Text("Appearance").tag(Pane.appearance)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top)

            Form {
                if pane == .visibility {
                    desktop
                    switching
                } else {
                    appearance
                }

                RestoreDefaultsButton { settings.restoreLabels() }
                    .help("Reset label visibility and appearance.")
            }
            .formStyle(.grouped)
        }
    }

    @ViewBuilder
    private var appearance: some View {
        Section {
            LabeledContent("Text color") {
                HStack(alignment: .center) {
                    if settings.labelColor == nil {
                        Text("Automatic").foregroundStyle(.secondary)
                    } else {
                        Button("Use Automatic Color") { settings.labelColor = nil }
                    }
                    SystemColorWell(color: $settings.color)
                }
            }
            Picker("Font weight", selection: $settings.desktopWeight) {
                ForEach(SettingsStore.LabelWeight.allCases) { Text($0.title).tag($0) }
            }
            Picker("Position", selection: $settings.desktopPosition) {
                ForEach(SettingsStore.LabelPosition.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Text shadow", isOn: $settings.textShadow)
        } header: {
            Text("Label Text")
        } footer: {
            Footnote("Automatic uses the macOS text color in the menu bar and white for desktop, flash, and Mission Control labels. A Space’s custom color takes precedence.")
        }
    }

    private var desktop: some View {
        Section("Desktop") {
            Toggle("Show Space name", isOn: $settings.showDesktopLabel)
            Group {
                Toggle("Show above windows", isOn: $settings.desktopLabelOnTop)
                    .help("Clicks pass through the label to the window below.")
                Toggle("Show above full-screen apps", isOn: $settings.desktopLabelOverFullscreen)
                    .disabled(!settings.desktopLabelOnTop)
                SliderRow(title: "Opacity", value: $settings.desktopOpacity, range: 0.1...1,
                          defaultValue: D.desktopOpacity, format: percent)
                SliderRow(title: "Size", value: $settings.desktopSize, range: 0.08...0.32,
                          defaultValue: D.desktopSize, format: percent)
            }
            .disabled(!settings.showDesktopLabel)
        }
    }

    private var switching: some View {
        Section("Switching Spaces") {
            Toggle("Flash Space name", isOn: $settings.showFlash)
            Group {
                Toggle("Include full-screen apps", isOn: $settings.flashFullscreen)
                Toggle("Include switches from Mission Control", isOn: $settings.flashFromMissionControl)
                SliderRow(title: "Fade duration", value: $settings.flashFade, range: 0...2,
                          defaultValue: D.flashFade, format: seconds)
                SliderRow(title: "Opacity", value: $settings.flashOpacity, range: 0.1...1,
                          defaultValue: D.flashOpacity, format: percent)
                SliderRow(title: "Size", value: $settings.flashSize, range: 0.08...0.32,
                          defaultValue: D.flashSize, format: percent)
            }
            .disabled(!settings.showFlash)
        }
    }

    private func percent(_ v: Double) -> String { v.formatted(.percent.precision(.fractionLength(0))) }
    private func seconds(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) + " s" }
}

/// A fixed-width readout keeps the slider still as its value changes.
struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            Slider(value: $value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
                .frame(width: 160)
            Text(format(value))
                .monospacedDigit()
                .frame(width: 54, alignment: .trailing)
            Button {
                value = defaultValue
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Reset \(title) to \(format(defaultValue))")
            .help("Reset to \(format(defaultValue))")
            .disabled(abs(value - defaultValue) < 0.001)
        }
    }
}

struct RestoreDefaultsButton: View {
    var title = "Restore Defaults"
    let action: () -> Void
    var body: some View {
        HStack {
            Spacer()
            Button(title, action: action)
        }
    }
}

/// The small gray text under a section.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}
