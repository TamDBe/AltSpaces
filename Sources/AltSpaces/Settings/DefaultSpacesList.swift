import SwiftUI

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
            let connected = monitor.spaces.lazy.map(\.displayNumber).max() ?? 1
            let last = Displays.last(supported: Displays.supported, connected: connected,
                                     used: settings.defaultSpaces.map(\.display))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows, id: \.entry.id) { row in
                            spaceRow(row, connected: connected, last: last).id(row.entry.id)
                        }
                    }
                }
                .onChange(of: naming) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .overlay {
                if settings.defaultSpaces.isEmpty {
                    Text("Click + to add a default Space.").foregroundStyle(.secondary)
                }
            }
            .frame(height: 170)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()
            HStack(spacing: 0) {
                barButton("plus", help: "Add a default Space", action: add)
                Divider().frame(height: 16)
                barButton("minus", help: "Remove from the list", action: removeSelected)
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
                        var updated = settings.defaultSpaces[i]
                        updated.name = trimmed.isEmpty ? "Desktop \(i + 1)" : trimmed
                        updated.style = style
                        settings.defaultSpaces[i] = updated
                    }
                    editing = nil
                },
                onCancel: { editing = nil })
        }
    }

    private struct Row {
        let entry: DefaultSpace
        let index: Int
        let position: Int
    }

    /// Count desktops independently on each display, in list order.
    private var rows: [Row] {
        var counts: [Int: Int] = [:]
        return settings.defaultSpaces.enumerated().map { index, entry in
            counts[entry.display, default: 0] += 1
            return Row(entry: entry, index: index, position: counts[entry.display, default: 0])
        }
    }

    private func spaceRow(_ row: Row, connected: Int, last: Int) -> some View {
        let entry = row.entry
        let selected = selection == entry.id
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                .help("Drag to reorder")
            Text("\(row.position)")
                .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary).monospacedDigit()
                .frame(width: 18, alignment: .trailing)
                .help("Desktop number on this display")
            if naming == entry.id {
                nameField(entry.id, placeholder: entry.name)
            } else {
                Text(entry.name.isEmpty ? "Untitled" : entry.name)
                    .font((entry.style ?? SpaceStyle()).font(size: 13, weight: .regular))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .lineLimit(1)
            }
            StyleDots(style: entry.style, size: 10)
            Spacer()
            displayPicker(entry, selected: selected, connected: connected, last: last)
            Button { selection = entry.id; editing = entry } label: {
                Image(systemName: "pencil").foregroundStyle(selected ? Color.white : Color.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Edit \(entry.name)")
            .help("Edit name and style")
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(selected ? Color.accentColor : (row.index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03)))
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

    private func displayPicker(_ entry: DefaultSpace, selected: Bool, connected: Int, last: Int) -> some View {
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
        .help(entry.display > connected ? "Display \(entry.display) isn't connected, so this Space is skipped" : "Display 1 is the main display. Others are numbered from left to right.")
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
        .accessibilityLabel(help)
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
