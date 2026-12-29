import AppKit

/// What the windows with a Space's name have in common, on the desktop
/// (DesktopLabelController) and on arrival (SpaceSwitchHUD).
@MainActor
enum SpaceLabelWindow {
    /// macOS 27: a Space closed in Mission Control takes its name with it. Else
    /// macOS moves the window to a desktop that stays, usually the one you see,
    /// and the name shows there until it is closed (0.1 s, measured on 27.3.1).
    /// Call it once the window is on screen.
    static func bind(_ window: NSWindow) {
        guard MissionControlTree.isInWindowManager else { return }
        SkyLight.bindToSpace(CGWindowID(window.windowNumber))
    }
}
