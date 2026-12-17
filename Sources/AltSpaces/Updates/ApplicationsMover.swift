import AppKit
import Security

/// Offers, once, to move AltSpaces into the Applications folder when it's run
/// from somewhere else, such as Downloads or the mounted disk image. Updates
/// and the Accessibility permission work best from Applications.
///
/// Only released builds (signed with a Developer ID) ask, so local builds in
/// `build/` never do.
@MainActor
enum ApplicationsMover {
    private static let suppressKey = "ApplicationsMover.dontAsk"

    static func offerIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: suppressKey), ReleaseBuild.isDeveloperIDSigned else { return }

        let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let source = originalURL(of: bundleURL)
        guard !isInApplications(source), let destinationFolder = applicationsFolder() else { return }
        let destination = destinationFolder.appendingPathComponent(source.lastPathComponent)

        let alert = NSAlert()
        alert.messageText = "Move AltSpaces to the Applications folder?"
        alert.informativeText = "AltSpaces is running from “\(source.deletingLastPathComponent().lastPathComponent)”. "
            + "In Applications it can update itself, and macOS keeps its Accessibility permission."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Do Not Move")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if alert.suppressionButton?.state == .on { defaults.set(true, forKey: suppressKey) }
        guard response == .alertFirstButtonReturn else { return }

        do {
            try move(from: source, runningFrom: bundleURL, to: destination)
            relaunch(destination)
        } catch {
            let failure = NSAlert(error: error)
            failure.messageText = "Couldn't move AltSpaces to Applications"
            failure.runModal()
        }
    }

    // MARK: - Where it is

    private static func isInApplications(_ url: URL) -> Bool {
        let path = url.path
        let folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return folders.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    /// /Applications, or ~/Applications when /Applications can't be written to.
    private static func applicationsFolder() -> URL? {
        let fm = FileManager.default
        let system = URL(fileURLWithPath: "/Applications")
        if fm.isWritableFile(atPath: system.path) { return system }
        let user = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        try? fm.createDirectory(at: user, withIntermediateDirectories: true)
        return fm.isWritableFile(atPath: user.path) ? user : nil
    }

    /// Where the app really is when Gatekeeper runs it from a random read-only
    /// copy ("App Translocation"), as it does for a quarantined app opened from Downloads.
    private static func originalURL(of url: URL) -> URL {
        guard url.path.contains("/AppTranslocation/"),
              let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let symbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else { return url }
        typealias Function = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        let original = unsafeBitCast(symbol, to: Function.self)
        return (original(url as CFURL, nil)?.takeRetainedValue() as URL?) ?? url
    }

    // MARK: - Moving

    private static func move(from source: URL, runningFrom running: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.trashItem(at: destination, resultingItemURL: nil)
        }
        // Copy from the running bundle (the translocated copy reads the same
        // files), then take the original away unless it's on a read-only disk image.
        try fm.copyItem(at: running, to: destination)
        if fm.isDeletableFile(atPath: source.path) {
            try? fm.trashItem(at: source, resultingItemURL: nil)
        }
        // So Gatekeeper doesn't ask again about the copy.
        _ = destination.withUnsafeFileSystemRepresentation { removexattr($0, "com.apple.quarantine", XATTR_NOFOLLOW) }
    }

    /// Opens the moved copy once this one has quit.
    private static func relaunch(_ app: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$1\"", "sh", app.path]
        try? task.run()
        NSApp.terminate(nil)
    }
}
