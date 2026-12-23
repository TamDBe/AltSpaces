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

    @MainActor private static var isExplaining = false

    @MainActor
    static func explainOnFirstLaunch() {
        let defaults = UserDefaults.standard
        let key = "didExplainAccessibility"
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        explainIfNeeded()
    }

    @MainActor
    static func explainIfNeeded() {
        guard !isTrusted, !isExplaining else { return }
        isExplaining = true
        defer { isExplaining = false }
        let alert = NSAlert()
        alert.messageText = "Enable Space switching"
        let steps: String
        if #available(macOS 27.3, *) {
            steps = "In System Settings → Privacy & Security, macOS lists AltSpaces under \(settingName), not Accessibility. Give it access to all apps: Mission Control isn’t one you can choose."
        } else {
            steps = "If AltSpaces is missing from the Accessibility list, use + to add this copy."
        }
        alert.informativeText = "AltSpaces needs access to switch Spaces, show names in Mission Control, and add or close desktops. You can name Spaces and see them in the menu bar without granting access. \(steps)"
        alert.addButton(withTitle: "Allow Access…")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { requestIfNeeded() }
    }

    /// Shows the system prompt that deep-links to Privacy & Security > Accessibility.
    static func requestIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) else { return }
        var pane = "Privacy_Accessibility"
        if #available(macOS 27.3, *) { pane = "Privacy" } // that link shows the list without AltSpaces
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(settings)
        }
    }
}
