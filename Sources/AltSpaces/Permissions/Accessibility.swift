import AppKit
import ApplicationServices

/// Accessibility permission helpers. AltSpaces needs this for Mission Control: its
/// labels, adding and closing Spaces, and the Space Switcher. Names and the menu
/// bar work without it.
enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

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
        alert.informativeText = "AltSpaces uses Accessibility to switch Spaces, show names in Mission Control, and add or close desktops. You can name Spaces and see them in the menu bar without granting access. If AltSpaces is missing from the Accessibility list, use + to add this copy."
        alert.addButton(withTitle: "Allow Accessibility Access…")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { requestIfNeeded() }
    }

    /// Shows the system prompt that deep-links to Privacy & Security > Accessibility.
    static func requestIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard !AXIsProcessTrustedWithOptions([key: true] as CFDictionary) else { return }
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settings)
        }
    }
}
