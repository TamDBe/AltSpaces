import AppKit
import SwiftUI

/// One entry of the default Spaces list: a name, the display it is for and an
/// optional label style.
struct DefaultSpace: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var style: SpaceStyle?
    /// See SpaceInfo.displayNumber.
    var display = 1

    init(name: String, display: Int = 1) {
        self.name = name
        self.display = display
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        style = try c.decodeIfPresent(SpaceStyle.self, forKey: .style)
        // Lists saved before defaults had a display.
        display = max(1, try c.decodeIfPresent(Int.self, forKey: .display) ?? 1)
    }
}

/// Every user setting, backed by UserDefaults. Changes publish immediately so
/// labels and the menu bar redraw live.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    enum MenuBarStyle: String, CaseIterable, Identifiable {
        case name, numberAndName, iconOnly
        var id: String { rawValue }
        var title: String {
            switch self {
            case .name: "Name"
            case .numberAndName: "Number · Name"
            case .iconOnly: "Icon only"
            }
        }
    }

    enum LabelWeight: String, CaseIterable, Identifiable {
        case regular, medium, semibold, bold, heavy, black
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var fontWeight: Font.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            case .black: .black
            }
        }
    }

    enum LabelPosition: String, CaseIterable, Identifiable {
        case upperThird, center, lowerThird
        var id: String { rawValue }
        var title: String {
            switch self {
            case .upperThird: "Upper third"
            case .center: "Center"
            case .lowerThird: "Lower third"
            }
        }
    }

    // MARK: Defaults

    enum Defaults {
        static let labelColor: [Double] = [1, 1, 1, 1]
        static let tintMenuBar = true
        static let menuBarBubbleColor: [Double] = [0, 0, 0, 0] // no color
        static let textShadow = true

        static let showDesktopLabel = true
        static let desktopLabelOnTop = false
        static let desktopLabelOverFullscreen = false
        static let desktopOpacity = 0.15
        static let desktopSize = 0.22
        static let desktopWeight = LabelWeight.bold
        static let desktopPosition = LabelPosition.center

        static let showFlash = true
        static let flashFade = 0.5
        static let flashOpacity = 1.0
        static let flashSize = 0.22
        static let flashFullscreen = true
        static let flashFromMissionControl = false

        static let menuBarStyle = MenuBarStyle.name
        static let menuIncludesFullscreen = true
        static let menuShowsNumbers = true
        static let nameFullscreenAfterApp = true
        static let showInMissionControl = true
        static let showFullscreenInMissionControl = true
        static let spaceSwitcherEnabled = true
        static let spaceSwitcherShortcut = SpaceSwitcherController.Shortcut.optionTab

        static let createSpacesAtLaunch = false
        static let overwriteNames = false
    }

    private let defaults = UserDefaults.standard

    // MARK: Labels (shared)

    @Published var labelColor: [Double] { didSet { defaults.set(labelColor, forKey: "labelColor") } }
    @Published var tintMenuBar: Bool { didSet { defaults.set(tintMenuBar, forKey: "tintMenuBar") } }
    /// The bubble behind the name in the menu bar, for Spaces without their own.
    /// Clear means no color, so no bubble.
    @Published var menuBarBubbleColor: [Double] { didSet { defaults.set(menuBarBubbleColor, forKey: "menuBarBubbleColor") } }
    @Published var textShadow: Bool { didSet { defaults.set(textShadow, forKey: "textShadow") } }

    // MARK: Desktop label

    @Published var showDesktopLabel: Bool { didSet { defaults.set(showDesktopLabel, forKey: "showDesktopLabel") } }
    /// Over app windows rather than behind them.
    @Published var desktopLabelOnTop: Bool { didSet { defaults.set(desktopLabelOnTop, forKey: "desktopLabelOnTop") } }
    /// On fullscreen app Spaces too, over the app (with desktopLabelOnTop).
    @Published var desktopLabelOverFullscreen: Bool { didSet { defaults.set(desktopLabelOverFullscreen, forKey: "desktopLabelOverFullscreen") } }
    @Published var desktopOpacity: Double { didSet { defaults.set(desktopOpacity, forKey: "desktopOpacity") } }
    @Published var desktopSize: Double { didSet { defaults.set(desktopSize, forKey: "desktopSize") } }
    @Published var desktopWeight: LabelWeight { didSet { defaults.set(desktopWeight.rawValue, forKey: "desktopWeight") } }
    @Published var desktopPosition: LabelPosition { didSet { defaults.set(desktopPosition.rawValue, forKey: "desktopPosition") } }

    // MARK: Over-apps flash

    @Published var showFlash: Bool { didSet { defaults.set(showFlash, forKey: "flashNameOnSwitch") } }
    @Published var flashFade: Double { didSet { defaults.set(flashFade, forKey: "flashFade") } }
    @Published var flashOpacity: Double { didSet { defaults.set(flashOpacity, forKey: "flashOpacity") } }
    @Published var flashSize: Double { didSet { defaults.set(flashSize, forKey: "flashSize") } }
    @Published var flashFromMissionControl: Bool { didSet { defaults.set(flashFromMissionControl, forKey: "flashFromMissionControl") } }
    @Published var flashFullscreen: Bool { didSet { defaults.set(flashFullscreen, forKey: "flashFullscreen") } }

    // MARK: General

    @Published var menuBarStyle: MenuBarStyle { didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") } }
    @Published var menuIncludesFullscreen: Bool { didSet { defaults.set(menuIncludesFullscreen, forKey: "menuIncludesFullscreen") } }
    @Published var menuShowsNumbers: Bool { didSet { defaults.set(menuShowsNumbers, forKey: "menuShowsNumbers") } }
    @Published var nameFullscreenAfterApp: Bool { didSet { defaults.set(nameFullscreenAfterApp, forKey: "nameFullscreenAfterApp") } }
    @Published var showInMissionControl: Bool { didSet { defaults.set(showInMissionControl, forKey: "showInMissionControl") } }
    /// Names on fullscreen app Spaces' thumbnails too.
    @Published var showFullscreenInMissionControl: Bool { didSet { defaults.set(showFullscreenInMissionControl, forKey: "showFullscreenInMissionControl") } }
    @Published var spaceSwitcherEnabled: Bool { didSet { defaults.set(spaceSwitcherEnabled, forKey: "spaceSwitcherEnabled") } }
    @Published var spaceSwitcherShortcut: SpaceSwitcherController.Shortcut { didSet { defaults.set(spaceSwitcherShortcut.rawValue, forKey: "spaceSwitcherShortcut") } }

    // MARK: Default Spaces

    @Published var defaultSpaces: [DefaultSpace] {
        didSet { defaults.set(try? JSONEncoder().encode(defaultSpaces), forKey: "defaultSpaces") }
    }
    @Published var createSpacesAtLaunch: Bool { didSet { defaults.set(createSpacesAtLaunch, forKey: "createSpacesAtLaunch") } }
    @Published var overwriteNames: Bool { didSet { defaults.set(overwriteNames, forKey: "overwriteNames") } }

    private init() {
        let d = UserDefaults.standard
        // The default fade was 0.25 s, then 0.2 s: a value still at one of those follows the new default.
        if let fade = d.object(forKey: "flashFade") as? Double, [0.25, 0.2].contains(where: { abs(fade - $0) < 0.001 }) { d.removeObject(forKey: "flashFade") }
        d.removeObject(forKey: "flashHold") // removed settings
        d.removeObject(forKey: "flashOnFirstVisit")
        d.removeObject(forKey: "fullscreenHold")
        d.removeObject(forKey: "hideWindowsWithShortcut")
        d.removeObject(forKey: "fullscreenFade")
        func value<T>(_ key: String, _ fallback: T) -> T { d.object(forKey: key) as? T ?? fallback }
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            d.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        labelColor = (d.array(forKey: "labelColor") as? [Double]).flatMap { $0.count == 4 ? $0 : nil } ?? Defaults.labelColor
        // The background color had a switch of its own: off is no color now.
        if let on = d.object(forKey: "menuBarBubble") as? Bool {
            if !on { d.removeObject(forKey: "menuBarBubbleColor") }
            d.removeObject(forKey: "menuBarBubble")
        }
        menuBarBubbleColor = (d.array(forKey: "menuBarBubbleColor") as? [Double]).flatMap { $0.count == 4 ? $0 : nil } ?? Defaults.menuBarBubbleColor
        tintMenuBar = value("tintMenuBar", Defaults.tintMenuBar)
        textShadow = value("textShadow", Defaults.textShadow)
        showDesktopLabel = value("showDesktopLabel", Defaults.showDesktopLabel)
        desktopLabelOnTop = value("desktopLabelOnTop", Defaults.desktopLabelOnTop)
        desktopLabelOverFullscreen = value("desktopLabelOverFullscreen", Defaults.desktopLabelOverFullscreen)
        desktopOpacity = value("desktopOpacity", Defaults.desktopOpacity)
        desktopSize = value("desktopSize", Defaults.desktopSize)
        desktopWeight = choice("desktopWeight", Defaults.desktopWeight)
        desktopPosition = choice("desktopPosition", Defaults.desktopPosition)
        showFlash = value("flashNameOnSwitch", Defaults.showFlash)
        flashFade = value("flashFade", Defaults.flashFade)
        flashOpacity = value("flashOpacity", Defaults.flashOpacity)
        flashSize = value("flashSize", Defaults.flashSize)
        flashFromMissionControl = value("flashFromMissionControl", Defaults.flashFromMissionControl)
        flashFullscreen = value("flashFullscreen", Defaults.flashFullscreen)
        menuBarStyle = choice("menuBarStyle", Defaults.menuBarStyle)
        menuIncludesFullscreen = value("menuIncludesFullscreen", Defaults.menuIncludesFullscreen)
        menuShowsNumbers = value("menuShowsNumbers", Defaults.menuShowsNumbers)
        nameFullscreenAfterApp = value("nameFullscreenAfterApp", Defaults.nameFullscreenAfterApp)
        showInMissionControl = value("showInMissionControl", Defaults.showInMissionControl)
        showFullscreenInMissionControl = value("showFullscreenInMissionControl", Defaults.showFullscreenInMissionControl)
        spaceSwitcherEnabled = value("spaceSwitcherEnabled", Defaults.spaceSwitcherEnabled)
        spaceSwitcherShortcut = choice("spaceSwitcherShortcut", Defaults.spaceSwitcherShortcut)
        if let data = d.data(forKey: "defaultSpaces"),
           let decoded = try? JSONDecoder().decode([DefaultSpace].self, from: data) {
            defaultSpaces = decoded
        } else {
            // Earlier builds stored names only.
            let migrated = (d.stringArray(forKey: "defaultSpaceNames") ?? []).map { DefaultSpace(name: $0) }
            d.set(try? JSONEncoder().encode(migrated), forKey: "defaultSpaces")
            defaultSpaces = migrated
        }
        createSpacesAtLaunch = value("createSpacesAtLaunch", Defaults.createSpacesAtLaunch)
        overwriteNames = value("overwriteNames", Defaults.overwriteNames)
    }

    // MARK: Color

    var color: Color {
        get { Color(nsColor: nsColor) }
        set { labelColor = SpaceStyle.components(of: newValue) }
    }

    var nsColor: NSColor { SpaceStyle.nsColor(labelColor) ?? .white }

    var bubbleColor: Color {
        get { SpaceStyle.nsColor(menuBarBubbleColor).map(Color.init(nsColor:)) ?? .clear }
        set { menuBarBubbleColor = SpaceStyle.components(of: newValue) }
    }
    /// Nil for no color.
    var bubble: NSColor? { SpaceStyle.nsColor(menuBarBubbleColor).flatMap { $0.alphaComponent < 0.01 ? nil : $0 } }

    // MARK: Restore defaults

    /// General: the menu bar, the menu, Mission Control and the Space Switcher.
    func restoreGeneral() {
        menuBarStyle = Defaults.menuBarStyle
        tintMenuBar = Defaults.tintMenuBar
        menuBarBubbleColor = Defaults.menuBarBubbleColor
        menuIncludesFullscreen = Defaults.menuIncludesFullscreen
        menuShowsNumbers = Defaults.menuShowsNumbers
        nameFullscreenAfterApp = Defaults.nameFullscreenAfterApp
        showInMissionControl = Defaults.showInMissionControl
        showFullscreenInMissionControl = Defaults.showFullscreenInMissionControl
        spaceSwitcherEnabled = Defaults.spaceSwitcherEnabled
        spaceSwitcherShortcut = Defaults.spaceSwitcherShortcut
    }

    /// The desktop and flash labels.
    func restoreLabels() {
        labelColor = Defaults.labelColor
        textShadow = Defaults.textShadow
        showDesktopLabel = Defaults.showDesktopLabel
        desktopLabelOnTop = Defaults.desktopLabelOnTop
        desktopLabelOverFullscreen = Defaults.desktopLabelOverFullscreen
        desktopOpacity = Defaults.desktopOpacity
        desktopSize = Defaults.desktopSize
        desktopWeight = Defaults.desktopWeight
        desktopPosition = Defaults.desktopPosition
        showFlash = Defaults.showFlash
        flashFade = Defaults.flashFade
        flashOpacity = Defaults.flashOpacity
        flashSize = Defaults.flashSize
        flashFullscreen = Defaults.flashFullscreen
        flashFromMissionControl = Defaults.flashFromMissionControl
    }

    /// Everything but the default Spaces list.
    func restoreAll() {
        restoreGeneral()
        restoreLabels()
        createSpacesAtLaunch = Defaults.createSpacesAtLaunch
        overwriteNames = Defaults.overwriteNames
    }
}

/// Shared look for the giant Space names (desktop label and over-apps flash).
struct SpaceNameText: View {
    let name: String
    let sizeFraction: Double
    let opacity: Double
    let weight: Font.Weight
    let position: SettingsStore.LabelPosition
    var style: SpaceStyle? = nil
    @ObservedObject var settings: SettingsStore

    var body: some View {
        GeometryReader { geo in
            Text(name)
                .font((style ?? SpaceStyle()).font(size: geo.size.height * sizeFraction, weight: weight))
                .foregroundStyle((style?.nsColor.map(Color.init(nsColor:)) ?? settings.color).opacity(opacity))
                .shadow(color: .black.opacity(settings.textShadow ? 0.4 : 0), radius: 16, y: 5)
                .lineLimit(1)
                .minimumScaleFactor(0.2)
                .padding(.horizontal, geo.size.width * 0.06)
                .frame(width: geo.size.width, height: geo.size.height / 3)
                .position(x: geo.size.width / 2, y: geo.size.height * yFraction)
        }
        .ignoresSafeArea()
    }

    /// Vertical center of the text as a fraction of screen height (from the top).
    private var yFraction: Double {
        switch position {
        case .upperThird: 1.0 / 6
        case .center: 0.5
        case .lowerThird: 5.0 / 6
        }
    }
}
