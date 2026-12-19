import AppKit
import SwiftUI

/// Optional per-Space look for its name labels. Unset parts use the global
/// Labels settings.
struct SpaceStyle: Codable, Hashable {
    /// sRGB RGBA, or nil for the global label color.
    var color: [Double]?
    /// Font family name, or nil for the system font (SF Pro).
    var fontFamily: String?

    /// Bubble behind the name in the menu bar: sRGB RGBA, empty for none, or nil
    /// for what Settings says.
    var bubble: [Double]?

    var isDefault: Bool { color == nil && fontFamily == nil && bubble == nil }

    var nsColor: NSColor? {
        color.flatMap(Self.nsColor)
    }

    static func nsColor(_ c: [Double]) -> NSColor? {
        c.count == 4 ? NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c[3]) : nil
    }

    static func components(of color: Color) -> [Double] {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map(Double.init)
    }

    /// SwiftUI font for the giant labels.
    func font(size: CGFloat, weight: Font.Weight) -> Font {
        guard let family = fontFamily else { return .system(size: size, weight: weight) }
        return .custom(family, size: size).weight(weight)
    }

    /// AppKit font (menu bar), falling back to `base` when the family is missing.
    func nsFont(base: NSFont) -> NSFont {
        guard let family = fontFamily,
              let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: base.pointSize)
        else { return base }
        return font
    }

    static var availableFamilies: [String] { NSFontManager.shared.availableFontFamilies.sorted() }
}

/// User configuration for one Space, keyed by the Space's UUID.
struct SpaceProfile: Codable, Hashable {
    var name: String
    /// Label look for this Space; nil = global Labels settings.
    var style: SpaceStyle?

    init(name: String, style: SpaceStyle? = nil) {
        self.name = name
        self.style = style
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        style = try c.decodeIfPresent(SpaceStyle.self, forKey: .style)
    }
}

/// Persists Space names and styles as JSON in
/// ~/Library/Application Support/AltSpaces/spaces.json.
@MainActor
final class SpaceStore: ObservableObject {
    @Published private(set) var profiles: [String: SpaceProfile] = [:]

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AltSpaces", isDirectory: true)

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.folder.appendingPathComponent("spaces.json")
        load()
    }

    func displayName(for space: SpaceInfo) -> String {
        if let name = profiles[space.uuid]?.name, !name.isEmpty { return name }
        return defaultName(for: space)
    }

    /// What a Space is called without a name of its own.
    func defaultName(for space: SpaceInfo) -> String {
        switch space.kind {
        case .desktop: return "Desktop \(space.index)"
        case .fullscreen:
            if SettingsStore.shared.nameFullscreenAfterApp {
                let names = space.appPIDs.compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
                if !names.isEmpty { return names.joined(separator: " | ") }
            }
            return "Fullscreen"
        case .other: return "Space"
        }
    }

    func update(_ space: SpaceInfo, name: String, style: SpaceStyle?) {
        profiles[space.uuid] = SpaceProfile(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            style: style?.isDefault == true ? nil : style
        )
        save()
    }

    /// Apply a whole list as one published change and one atomic file write.
    func apply(_ entries: [DefaultSpace], to desktops: [SpaceInfo], using plan: DefaultSpacePlan,
               overwrite: Bool) -> Int {
        var updated = profiles
        var count = 0
        for pair in plan.pairs {
            let entry = entries[pair.entry]
            let uuid = desktops[pair.desktop].uuid
            let existing = updated[uuid] ?? SpaceProfile(name: "")
            var profile = existing
            let name = entry.name.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, existing.name.isEmpty || overwrite {
                profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let style = entry.style.flatMap { $0.isDefault ? nil : $0 }
            // Replacing a named entry also restores its default style.
            if overwrite ? (!name.isEmpty || style != nil) : existing.style == nil {
                profile.style = style
            }
            if profile != existing {
                updated[uuid] = profile
                count += 1
            }
        }
        if count > 0 {
            profiles = updated
            save()
        }
        return count
    }

    func style(for space: SpaceInfo) -> SpaceStyle? {
        profiles[space.uuid]?.style
    }

    /// The bubble behind this Space's name in the menu bar, if any.
    func menuBarBubble(for space: SpaceInfo) -> NSColor? {
        if let own = style(for: space)?.bubble { return SpaceStyle.nsColor(own) }
        return SettingsStore.shared.bubble
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: SpaceProfile].self, from: data)
        else { return }
        profiles = decoded
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(profiles).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("AltSpaces: failed to save spaces.json: \(error)")
        }
    }
}
