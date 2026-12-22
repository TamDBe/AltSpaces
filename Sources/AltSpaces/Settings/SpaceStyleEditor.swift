import AppKit
import SwiftUI

/// Edits a Space's name and label style (font family, color, menu bar bubble). Used from the
/// menu bar list (pencil) and from Settings › Spaces (default entries).
struct SpaceStyleEditor: View {
    let title: String
    let placeholder: String
    let onDone: (String, SpaceStyle?) -> Void
    let onCancel: () -> Void

    @ObservedObject private var settings = SettingsStore.shared
    @State private var name: String
    @State private var fontFamily: String?
    @State private var useCustomColor: Bool
    @State private var color: Color
    @State private var bubble: Bubble
    @State private var bubbleColor: Color
    @State private var fontSearch = ""

    /// The bubble behind the name in the menu bar.
    private enum Bubble: String, CaseIterable, Identifiable {
        case standard = "Default", none = "None", color = "Color"
        var id: String { rawValue }
    }

    private static let families = SpaceStyle.availableFamilies
    private static let swatches: [(name: String, color: Color)] = [
        ("White", .white), ("Black", .black), ("Red", .red), ("Orange", .orange),
        ("Yellow", .yellow), ("Green", .green), ("Mint", .mint), ("Teal", .teal),
        ("Blue", .blue), ("Indigo", .indigo), ("Purple", .purple), ("Pink", .pink)
    ]

    init(title: String, name: String, placeholder: String, style: SpaceStyle?,
         onDone: @escaping (String, SpaceStyle?) -> Void, onCancel: @escaping () -> Void) {
        self.title = title
        self.placeholder = placeholder
        self.onDone = onDone
        self.onCancel = onCancel
        _name = State(initialValue: name)
        _fontFamily = State(initialValue: style?.fontFamily)
        _useCustomColor = State(initialValue: style?.color != nil)
        _bubble = State(initialValue: style?.bubble.map { $0.isEmpty ? .none : .color } ?? .standard)
        _bubbleColor = State(initialValue: style?.bubble.flatMap(SpaceStyle.nsColor).map(Color.init(nsColor:)) ?? Self.standardBubble)
        _color = State(initialValue: style?.nsColor.map(Color.init(nsColor:)) ?? SettingsStore.shared.color)
    }

    private var style: SpaceStyle? {
        let s = SpaceStyle(color: useCustomColor ? SpaceStyle.components(of: color) : nil, fontFamily: fontFamily,
                           bubble: bubble == .standard ? nil : bubble == .none ? [] : SpaceStyle.components(of: bubbleColor))
        return s.isDefault ? nil : s
    }

    /// The color to start from: the one in Settings, or blue if there's none.
    private static var standardBubble: Color { SettingsStore.shared.bubble.map(Color.init(nsColor:)) ?? .blue }

    private var filteredFamilies: [String] {
        let q = fontSearch.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? Self.families : Self.families.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).lineLimit(1)

            preview

            LabeledContent("Name") {
                TextField("Name", text: $name, prompt: Text(placeholder))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Font")
                    Spacer()
                    Text(fontFamily ?? "System Font").foregroundStyle(.secondary).lineLimit(1)
                }
                TextField("Search fonts", text: $fontSearch).textFieldStyle(.roundedBorder)
                ScrollViewReader { proxy in
                    List {
                        fontRow(nil, label: "System Font", font: .system(size: 13))
                        ForEach(filteredFamilies, id: \.self) { family in
                            fontRow(family, label: family, font: .custom(family, size: 13))
                        }
                    }
                    .listStyle(.bordered)
                    .frame(minHeight: 180, maxHeight: .infinity)
                    .onAppear { if let f = fontFamily { proxy.scrollTo(f, anchor: .center) } }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Color")
                    Spacer()
                    Picker("Color", selection: $useCustomColor) {
                        Text("Default").tag(false)
                        Text("Custom").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                swatchRow($color) { useCustomColor = true }
                    .opacity(useCustomColor ? 1 : 0.5)
                // Always there, so nothing moves as this is switched.
                Text("Uses the color in Settings › Labels.").font(.caption).foregroundStyle(.secondary)
                    .opacity(useCustomColor ? 0 : 1)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Menu bar background")
                    Spacer()
                    Picker("Menu bar background", selection: $bubble) { ForEach(Bubble.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                // The colors stay in place whichever is picked, so nothing moves.
                swatchRow(Binding(get: { bubble == .none ? .clear : bubbleColor },
                                  set: { if NSColor($0).alphaComponent < 0.01 { bubble = .none } else { bubbleColor = $0; bubble = .color } }),
                          allowsNone: true) {}
                    .opacity(bubble == .color ? 1 : 0.5)
                Text(settings.bubble == nil ? "Default is transparent." : "Uses the background in Settings › General.")
                    .font(.caption).foregroundStyle(.secondary)
                    .opacity(bubble == .standard ? 1 : 0)
            }

            HStack {
                Button("Reset Style") {
                    fontFamily = nil
                    useCustomColor = false
                    color = settings.color
                    bubble = .standard
                    bubbleColor = Self.standardBubble
                }
                .disabled(style == nil)
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
                Button("Done") { onDone(name, style) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 460, maxWidth: .infinity, minHeight: 670, idealHeight: 690, maxHeight: .infinity, alignment: .topLeading)
    }

    private func swatchRow(_ chosen: Binding<Color>, allowsNone: Bool = false, picked: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(Self.swatches, id: \.name) { swatch in
                Button {
                    chosen.wrappedValue = swatch.color
                    picked()
                } label: {
                    Circle().fill(swatch.color)
                        .overlay(Circle().strokeBorder(.separator))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(swatch.name)
            }
            Spacer()
            SystemColorWell(color: Binding(get: { chosen.wrappedValue }, set: { chosen.wrappedValue = $0; picked() }), allowsNone: allowsNone)
        }
    }

    private var preview: some View {
        let shown = name.trimmingCharacters(in: .whitespaces).isEmpty ? placeholder : name
        return ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.25))
            Text(shown)
                .font((style ?? SpaceStyle()).font(size: 32, weight: settings.desktopWeight.fontWeight))
                .foregroundStyle(useCustomColor ? color : settings.color)
                .shadow(color: .black.opacity(settings.textShadow ? 0.4 : 0), radius: 3)
                .lineLimit(1).minimumScaleFactor(0.4)
                .padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 80)
    }

    private func fontRow(_ family: String?, label: String, font: Font) -> some View {
        Button {
            fontFamily = family
        } label: {
            HStack {
                Text(label).font(font).lineLimit(1)
                Spacer()
                if fontFamily == family { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(fontFamily == family ? .isSelected : [])
        .id(family ?? "__system__")
    }
}

/// Shows the editor in its own small floating window. Used from the menu bar
/// popover, which closes as soon as anything else (like the color panel) takes focus.
@MainActor
enum SpaceStyleEditorWindow {
    private static var window: NSWindow?

    static func show(for space: SpaceInfo, store: SpaceStore) {
        window?.close()
        let close = { window?.close(); window = nil }
        let editor = SpaceStyleEditor(
            title: "Edit \(store.displayName(for: space))",
            name: store.profiles[space.uuid]?.name ?? "",
            placeholder: store.defaultName(for: space),
            style: store.style(for: space),
            onDone: { name, style in
                if store.update(space, name: name, style: style) {
                    close()
                } else if let message = store.readError ?? store.writeError {
                    let alert = NSAlert()
                    alert.messageText = "Couldn’t save Space"
                    alert.informativeText = message
                    if let window { alert.beginSheetModal(for: window) }
                }
            },
            onCancel: close)
        let host = NSHostingController(rootView: editor)
        host.sizingOptions = [.minSize]
        let w = NSPanel(contentViewController: host)
        w.styleMask = [.titled, .closable, .resizable]
        w.setContentSize(NSSize(width: 460, height: 690))
        w.contentMinSize = NSSize(width: 460, height: 670)
        w.title = "Space Name & Style"
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window = w
        NSApp.activate(ignoringOtherApps: true)
        // Center on the screen with the mouse (where the menu was used).
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let v = screen.visibleFrame, f = w.frame
            w.setFrameOrigin(NSPoint(x: v.midX - f.width / 2, y: v.midY - f.height / 2))
        } else {
            w.center()
        }
        w.makeKeyAndOrderFront(nil)
    }
}

/// The standard macOS color control (as in Apple's apps): a swatch of the
/// current color plus the multicolor wheel button that opens the Colors panel.
struct SystemColorWell: NSViewRepresentable {
    @Binding var color: Color
    /// Offers "no color" too, as the black square with a red slash that Mac apps have.
    var allowsNone = false

    func makeNSView(context: Context) -> NSColorWell {
        let well = allowsNone ? EmptyableColorWell(frame: NSRect(x: 0, y: 0, width: 64, height: 24)) : NSColorWell()
        well.colorWellStyle = .expanded
        well.supportsAlpha = allowsNone // or "no color" would turn into black
        well.color = NSColor(color)
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        return well
    }

    /// Its own small size: in a form it would stretch into a wide bar.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSColorWell, context: Context) -> CGSize? {
        CGSize(width: 64, height: 24)
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.parent = self
        let current = NSColor(color).usingColorSpace(.sRGB)
        if well.color.usingColorSpace(.sRGB) != current { well.color = NSColor(color) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: SystemColorWell
        init(_ parent: SystemColorWell) { self.parent = parent }
        @MainActor @objc func changed(_ sender: NSColorWell) {
            // The Colors window keeps the opacity: a color picked there while there
            // is none would stay invisible.
            if sender.color.alphaComponent < 0.01, let new = sender.color.usingColorSpace(.sRGB),
               let old = NSColor(parent.color).usingColorSpace(.sRGB), old.alphaComponent < 0.01,
               max(abs(new.redComponent - old.redComponent), abs(new.greenComponent - old.greenComponent), abs(new.blueComponent - old.blueComponent)) > 0.02 {
                sender.color = new.withAlphaComponent(1)
                if sender.isActive { NSColorPanel.shared.color = sender.color }
            }
            parent.color = Color(nsColor: sender.color)
        }
    }
}

/// A color well that can be empty. AppKit's color grid has a cell for that, the
/// one its text controls show, but only offers it when asked to; and the well
/// itself would show "no color" as plain black.
private final class EmptyableColorWell: NSColorWell {
    /// What AppKit asks before showing the empty cell (as tried on macOS 26; without
    /// it the cell is just missing).
    @objc func isEmptyColorEnabled() -> Bool { true }

    private let slash = Slash()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(slash)
        update()
    }
    required init?(coder: NSCoder) { nil }

    override var color: NSColor { didSet { update() } }
    private func update() { slash.isHidden = color.alphaComponent > 0.01 }

    override func layout() {
        super.layout()
        // The swatch, left of the button for the Colors window.
        slash.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - 25), height: bounds.height)
    }

    /// Looks like the empty cell in the color grid.
    private final class Slash: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            let shape = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5) // covers the well's own corners
            shape.addClip()
            NSColor(white: 0.11, alpha: 1).setFill()
            shape.fill()
            let line = NSBezierPath()
            line.move(to: NSPoint(x: bounds.minX, y: isFlipped ? bounds.maxY : bounds.minY))
            line.line(to: NSPoint(x: bounds.maxX, y: isFlipped ? bounds.minY : bounds.maxY))
            line.lineWidth = 1.5
            NSColor.systemRed.setStroke()
            line.stroke()
        }
    }
}

/// A dot for a Space's own name color, and a second one for its own menu bar
/// background, when set.
struct StyleDots: View {
    let style: SpaceStyle?
    let size: CGFloat

    var body: some View {
        HStack(spacing: 3) {
            if let c = style?.nsColor { dot(c, Circle(), help: "Name color") }
            // Rounded like the menu bar bubble, so it reads apart from the name color.
            if let b = style?.bubble, let c = SpaceStyle.nsColor(b) {
                dot(c, RoundedRectangle(cornerRadius: size * 0.3), help: "Menu bar background")
            }
        }
    }

    private func dot(_ color: NSColor, _ shape: some InsettableShape, help: String) -> some View {
        shape.fill(Color(nsColor: color)).overlay(shape.strokeBorder(.separator))
            .frame(width: size, height: size).help(help)
    }
}
