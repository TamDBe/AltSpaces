import AppKit
import ApplicationServices

/// Accessibility permission helpers. AltSpaces needs this for Mission Control: its
/// labels, adding and closing Spaces, and the Space Switcher. Names and the menu
/// bar work without it.
enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() && !isRefusedByMissionControl }

    /// macOS 27.3 can limit access to some apps only. Mission Control then
    /// refuses us, though the process counts as trusted.
    private static var isRefusedByMissionControl: Bool {
        guard #available(macOS 27.3, *), let root = MissionControlTree.root else { return false }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(root, kAXRoleAttribute as CFString, &value) == .apiDisabled
    }

    /// The Privacy & Security setting that lists AltSpaces.
    static var settingName: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        if #available(macOS 27, *) { return "Device Control and Data Access" }
        return "Accessibility"
    }

    /// Shows the system prompt, which adds AltSpaces to the list in System Settings,
    /// and opens that list, so it doesn't take a click in the prompt. The link is the
    /// same on every version: from macOS 27.3 it opens System & App Protection Override
    /// (Privacy_AccessibilityApps is the page now called Accessibility, which doesn't
    /// list AltSpaces).
    static func requestIfNeeded() {
        guard !isTrusted else { return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }
}
