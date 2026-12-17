import AppKit
import Combine
import Sparkle

/// Checks for and installs new versions with Sparkle. The feed is `SUFeedURL`
/// in Info.plist and updates must be signed with the key in `SUPublicEDKey`.
///
/// Only released builds (signed with a Developer ID) start Sparkle, so a local
/// development build never offers to replace itself with a released version.
/// To try the updater in a local build, launch it with ALTSPACES_UPDATER=1.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    /// Whether "Check for Updates…" can run now (not while a check is going on).
    @Published private(set) var canCheckForUpdates = false
    let isEnabled: Bool

    private let controller: SPUStandardUpdaterController?

    private init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let forced = ProcessInfo.processInfo.environment["ALTSPACES_UPDATER"] == "1"
        isEnabled = !key.isEmpty && !feed.isEmpty && Bundle.main.bundleURL.pathExtension == "app"
            && (ReleaseBuild.isDeveloperIDSigned || forced)
        guard isEnabled else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheckForUpdates)
    }

    func checkForUpdates() {
        // A menu bar app isn't active, so bring the update window to the front.
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    /// Whether Sparkle checks on its own, once a day by default.
    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }
}
