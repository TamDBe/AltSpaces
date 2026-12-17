import AppKit

/// Hooks the per-Space name labels (SpaceSwitchHUD) to Space changes, renames
/// and display changes.
@MainActor
final class SwitchFlashCoordinator {
    private let store: SpaceStore
    private let hud: SpaceSwitchHUD
    private let screens: DesktopLabelController

    init(store: SpaceStore, hud: SpaceSwitchHUD, screens: DesktopLabelController) {
        self.store = store
        self.hud = hud
        self.screens = screens
    }

    /// Called when a display changes to another Space.
    func spaceDidChange(to space: SpaceInfo, quiet: Bool = false) {
        hud.spaceDidChange(to: space, name: store.displayName(for: space), style: store.style(for: space),
                           screen: screens.screen(forDisplay: space.displayUUID), quiet: quiet)
    }

    func spacesDidChange(_ spaces: [SpaceInfo]) {
        hud.update(spaces: spaces, store: store, screens: screens)
    }

    /// Mission Control is opening from a fullscreen app on these displays.
    func willRevealDesktops(on displays: Set<String>, spaces: [SpaceInfo]) {
        for display in displays {
            hud.willReveal(desktops: spaces.filter { $0.displayUUID == display && $0.kind == .desktop }.map(\.id), on: display)
        }
    }

    func willNotRevealDesktops() { hud.willNotReveal() }

    func missionControlDidOpen() { hud.missionControlDidOpen() }
    func missionControlDidClose() { hud.missionControlDidClose() }

    func suspend() { hud.suspend() }
    func prepare(spaces: [SpaceInfo]) {
        hud.prepare(spaces: spaces, store: store, screens: screens)
    }
    func resume(spaces: [SpaceInfo]) {
        hud.resume(spaces: spaces)
        hud.update(spaces: spaces, store: store, screens: screens)
    }

    func screensDidChange() {
        hud.reset()
    }
}
