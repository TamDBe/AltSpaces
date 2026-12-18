import ServiceManagement
import SwiftUI

/// The Settings window, one tab for each part of AltSpaces.
struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var provisioner: SpaceProvisioner

    var body: some View {
        TabView {
            GeneralSettingsTab().tabItem { Label("General", systemImage: "gearshape") }
            SwitcherSettingsTab().tabItem { Label("Switcher", systemImage: "command") }
            SpacesSettingsTab().tabItem { Label("Spaces", systemImage: "rectangle.split.3x1") }
            LabelsSettingsTab().tabItem { Label("Labels", systemImage: "textformat.size") }
        }
        .frame(width: 500)
        .environmentObject(settings)
        .environmentObject(provisioner)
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
                Toggle("Color the name", isOn: $settings.tintMenuBar)
                    .help("Uses the Space's own color, or the label color.")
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
                LabeledContent("Names and styles") {
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: SpaceStore.folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(SpaceStore.folder)
                    }
                }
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
                Footnote("Opens Mission Control. Keep holding the modifier and press the key again for the next Space (⇧ or ← for the previous, 1–9 to jump), then release to switch. Esc cancels.")
            }

            Section {
                Toggle("Show Space names in Mission Control", isOn: $settings.showInMissionControl)
            } footer: {
                Footnote("Needs Accessibility access, as does the Space Switcher.")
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
                Toggle("Replace names I've set", isOn: $settings.overwriteNames)
            } footer: {
                Footnote("With Launch at login on, this happens each time your Mac starts.")
            }
        }
        .formStyle(.grouped)
    }
}

/// An ordered list in the style of System Settings lists (Login Items):
/// bordered rows with selection, a pencil on each row, and a +/− bar along
/// the bottom edge. Rows reorder by drag and drop.
struct DefaultSpacesList: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var monitor: SpaceMonitor
    @State private var selection: DefaultSpace.ID?
    @State private var editing: DefaultSpace?
    @State private var dropTarget: DefaultSpace.ID?
    /// The row whose name is being typed in the list, and what's typed so far.
    @State private var naming: DefaultSpace.ID?
    @State private var typedName = ""
    @FocusState private var focusedName: DefaultSpace.ID?
    /// Clicks on rows and the like don't take the focus away by themselves.
    @State private var clickMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(settings.defaultSpaces.enumerated()), id: \.element.id) { index, entry in
                            row(index: index, entry: entry).id(entry.id)
                        }
                    }
                }
                .onChange(of: naming) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .overlay {
                if settings.defaultSpaces.isEmpty {
                    Text("No default Spaces").foregroundStyle(.tertiary)
                }
            }
            .frame(height: 170)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()
            HStack(spacing: 0) {
                barButton("plus", help: "Add a Space", action: add)
                Divider().frame(height: 16)
                barButton("minus", help: "Remove the selected Space", action: removeSelected)
                    .disabled(selection == nil)
                Spacer()
            }
            .frame(height: 24)
            .background(.quaternary.opacity(0.4))
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        .padding(.vertical, 2)
        .onDisappear(perform: commitName)
        .sheet(item: $editing) { entry in
            let index = settings.defaultSpaces.firstIndex { $0.id == entry.id } ?? 0
            SpaceStyleEditor(
                title: "Default Space \(index + 1)",
                name: entry.name,
                placeholder: "Desktop \(index + 1)",
                style: entry.style,
                onDone: { name, style in
                    if let i = settings.defaultSpaces.firstIndex(where: { $0.id == entry.id }) {
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        settings.defaultSpaces[i].name = trimmed.isEmpty ? "Desktop \(i + 1)" : trimmed
                        settings.defaultSpaces[i].style = style
                    }
                    editing = nil
                },
                onCancel: { editing = nil })
        }
    }

    private func row(index: Int, entry: DefaultSpace) -> some View {
        let selected = selection == entry.id
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                .help("Drag to reorder")
            Text("\(positionOnDisplay(index))")
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary).monospacedDigit()
                .frame(width: 18, alignment: .trailing)
                .help("Which desktop on its display gets this name")
            if naming == entry.id {
                nameField(entry.id, placeholder: entry.name)
            } else {
                Text(entry.name.isEmpty ? "Untitled" : entry.name)
                    .font((entry.style ?? SpaceStyle()).font(size: 13, weight: .regular))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .lineLimit(1)
            }
            if let c = entry.style?.nsColor {
                Circle().fill(Color(nsColor: c)).overlay(Circle().strokeBorder(.separator)).frame(width: 10, height: 10)
            }
            Spacer()
            displayPicker(entry, selected: selected)
            Button { selection = entry.id; editing = entry } label: {
                Image(systemName: "pencil").foregroundStyle(selected ? Color.white : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Edit name, font and color")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(selected ? Color.accentColor : (index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03)))
        .overlay(alignment: .top) {
            if dropTarget == entry.id { Rectangle().fill(Color.accentColor).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { selection = entry.id; editing = entry }
        .onTapGesture { selection = entry.id }
        .draggable(entry.id.uuidString) {
            Text(entry.name).padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let id = UUID(uuidString: raw) else { return false }
            move(id, before: entry.id)
            return true
        } isTargeted: { targeted in
            if targeted { dropTarget = entry.id } else if dropTarget == entry.id { dropTarget = nil }
        }
    }

    /// Return or clicking elsewhere adds the name; Esc, or no name, adds nothing.
    private func nameField(_ id: DefaultSpace.ID, placeholder: String) -> some View {
        TextField("Name", text: $typedName, prompt: Text(placeholder))
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 5)
            .frame(maxWidth: 220)
            .frame(height: 21)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
            .focused($focusedName, equals: id)
            .onAppear {
                DispatchQueue.main.async { focusedName = id }
                clickMonitor = clickMonitor ?? NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                    let hit = event.window?.contentView?.superview?.hitTest(event.locationInWindow)
                    if !(hit is NSText || hit is NSTextField) { commitName() }
                    return event
                }
            }
            .onSubmit(commitName)
            .onExitCommand { typedName = ""; commitName() }
            .onChange(of: focusedName) { old, new in
                if old == id, new != id, naming == id { commitName() }
            }
    }

    private func commitName() {
        guard let id = naming else { return }
        let name = typedName.trimmingCharacters(in: .whitespaces)
        naming = nil
        typedName = ""
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        guard let i = settings.defaultSpaces.firstIndex(where: { $0.id == id }) else { return }
        if name.isEmpty {
            settings.defaultSpaces.remove(at: i)
            if selection == id { selection = settings.defaultSpaces.last?.id }
        } else {
            settings.defaultSpaces[i].name = name
        }
    }

    /// Desktops are counted per display.
    private func positionOnDisplay(_ index: Int) -> Int {
        let list = settings.defaultSpaces
        return list[...index].filter { $0.display == list[index].display }.count
    }

    private var connectedDisplays: Int { monitor.spaces.map(\.displayNumber).max() ?? 1 }

    /// Offers as many displays as the Mac supports, connected or not, to set them up ahead.
    private func displayPicker(_ entry: DefaultSpace, selected: Bool) -> some View {
        let connected = connectedDisplays
        let last = Displays.last(supported: Displays.supported, connected: connected, used: settings.defaultSpaces.map(\.display))
        return Menu {
            Picker("Display", selection: Binding(
                get: { entry.display },
                set: { display in
                    guard let i = settings.defaultSpaces.firstIndex(where: { $0.id == entry.id }) else { return }
                    settings.defaultSpaces[i].display = display
                }
            )) {
                ForEach(1...last, id: \.self) { number in
                    Text("Display \(number)" + (number > connected ? " (not connected)" : "")).tag(number)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text("Display \(entry.display)")
                .font(.system(size: 11))
                .foregroundStyle((selected ? Color.white : Color.secondary).opacity(entry.display > connected ? 0.6 : 1))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(entry.display > connected ? "Display \(entry.display) isn't connected, so this Space is skipped" : "The display this Space is created on")
    }

    /// Moves the dragged entry into the slot of the row it was dropped on.
    private func move(_ id: UUID, before target: UUID) {
        dropTarget = nil
        guard id != target,
              let from = settings.defaultSpaces.firstIndex(where: { $0.id == id }),
              let to = settings.defaultSpaces.firstIndex(where: { $0.id == target })
        else { return }
        var list = settings.defaultSpaces
        let item = list.remove(at: from)
        list.insert(item, at: to)
        settings.defaultSpaces = list
        selection = id
    }

    private func barButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    /// The new row's name is typed right in the list; the pencil has the rest.
    private func add() {
        commitName()
        let display = settings.defaultSpaces.first { $0.id == selection }?.display ?? 1
        let entry = DefaultSpace(name: "Desktop \(settings.defaultSpaces.count + 1)", display: display)
        settings.defaultSpaces.append(entry)
        selection = entry.id
        naming = entry.id
    }

    private func removeSelected() {
        if naming != nil, naming == selection { typedName = ""; commitName(); return }
        commitName()
        guard let id = selection, let index = settings.defaultSpaces.firstIndex(where: { $0.id == id }) else { return }
        settings.defaultSpaces.remove(at: index)
        let remaining = settings.defaultSpaces
        selection = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }
}

// MARK: - Labels

struct LabelsSettingsTab: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Form {
            Section("Appearance") {
                LabeledContent("Color") {
                    SystemColorWell(color: $settings.color)
                }
                Picker("Weight", selection: $settings.desktopWeight) {
                    ForEach(SettingsStore.LabelWeight.allCases) { Text($0.title).tag($0) }
                }
                Picker("Position", selection: $settings.desktopPosition) {
                    ForEach(SettingsStore.LabelPosition.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Shadow", isOn: $settings.textShadow)
            }

            Section {
                Toggle("Show on the desktop", isOn: $settings.showDesktopLabel)
                Group {
                    Toggle("Show above windows", isOn: $settings.desktopLabelOnTop)
                        .help("Clicks go through it.")
                    SliderRow(title: "Opacity", value: $settings.desktopOpacity, range: 0.1...1, format: Self.percent)
                    SliderRow(title: "Size", value: $settings.desktopSize, range: 0.08...0.32, format: Self.percent)
                }
                .disabled(!settings.showDesktopLabel)
            } header: {
                Text("Desktop Label")
            } footer: {
                Footnote("The Space's name, large, on its wallpaper.")
            }

            Section {
                Toggle("Show when switching Spaces", isOn: $settings.showFlash)
                Group {
                    Toggle("Also for fullscreen apps", isOn: $settings.flashFullscreen)
                    Toggle("Also when switching in Mission Control", isOn: $settings.flashFromMissionControl)
                    SliderRow(title: "Fade", value: $settings.flashFade, range: 0...2, format: Self.seconds)
                    SliderRow(title: "Opacity", value: $settings.flashOpacity, range: 0.1...1, format: Self.percent)
                    SliderRow(title: "Size", value: $settings.flashSize, range: 0.08...0.32, format: Self.percent)
                }
                .disabled(!settings.showFlash)
            } header: {
                Text("Flash Label")
            } footer: {
                VStack(alignment: .leading, spacing: 16) {
                    Footnote("The name over your windows as you arrive on a Space, then fading out.")
                    HStack {
                        Spacer()
                        Button("Restore Defaults") { settings.restoreLabels() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    private static func seconds(_ v: Double) -> String { String(format: "%.1f s", v) }
}

/// A slider with its value at the trailing edge, as in System Settings.
struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range).labelsHidden()
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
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
