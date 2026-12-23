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
        return "Accessibility"
    }

    /// Shows the system prompt that deep-links to Privacy & Security > Accessibility.
    /// From macOS 27.3 that list doesn't have AltSpaces, so open the page above it.
    static func requestIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if #available(macOS 27.3, *), !isTrusted,
           let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(settings)
        }
    }
}
