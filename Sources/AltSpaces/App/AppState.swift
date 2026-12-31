import AppKit
import Combine

/// Wires the Space monitor, the saved names, the labels and the menu bar together.
@MainActor
final class AppState: ObservableObject {
    let monitor = SpaceMonitor()
    let store = SpaceStore()
    let desktopLabels = DesktopLabelController()
    let switchHUD = SpaceSwitchHUD()
    let missionControlLabel = MissionControlLabel()
    let spaceSwitcher = SpaceSwitcherController()
    let missionControlSlide = MissionControlSlide()
    /// The names in Mission Control's thumbnails on macOS 27.
    let thumbnailNames = ThumbnailNames()
    private let spaceMoves = SpaceMoves()
    private let menuBarNames: MenuBarNames
    private let menuBarRightClick = MenuBarRightClick()
    private let menuBarToolTip = MenuBarToolTip()
    private(set) var flashCoordinator: SwitchFlashCoordinator!

    let settings = SettingsStore.shared
    private(set) var provisioner: SpaceProvisioner!

    @Published private(set) var accessibilityTrusted = Accessibility.isTrusted

    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?
    private var displayLayout = DisplayLayout(DisplayLayout.current)

    init() {
        menuBarNames = MenuBarNames(monitor: monitor, store: store)
        flashCoordinator = SwitchFlashCoordinator(store: store, hud: switchHUD, screens: desktopLabels)
        provisioner = SpaceProvisioner(monitor: monitor, store: store)
        missionControlLabel.workingDisplay = { [weak self] in
            // Going to another display changes no Space, so nothing refreshed the
            // monitor. (Before macOS 27 the shortcut does, unless it's open already.)
            MissionControlTree.isInWindowManager ? self?.monitor.snapshot().current?.displayUUID : self?.monitor.current?.displayUUID
        }
        missionControlLabel.screenForDisplay = { [weak self] in self?.desktopLabels.screen(forDisplay: $0) }
        missionControlLabel.spacesForBars = { [weak self] in
            guard let self else { return [] }
            return self.monitor.snapshot().spaces.map { ($0, self.store.displayName(for: $0), self.store.style(for: $0)) }
        }
        missionControlLabel.fullscreenDisplays = { [weak self] in
            Dictionary((self?.monitor.spaces ?? []).filter { $0.isCurrent && $0.kind == .fullscreen }.map { ($0.displayUUID, $0.id) },
                       uniquingKeysWith: { first, _ in first })
        }
        missionControlLabel.opensFromFullscreen = { [weak self] displays in
            guard let self else { return }
            self.flashCoordinator.willRevealDesktops(on: displays, spaces: self.monitor.spaces)
        }
        thumbnailNames.screenForDisplay = { [weak self] in self?.desktopLabels.screen(forDisplay: $0) }
        thumbnailNames.spaces = { [weak self] in self?.monitor.snapshot().spaces ?? [] }
        thumbnailNames.name = { [weak self] in (self?.store.displayName(for: $0) ?? "", self?.store.style(for: $0)) }
        thumbnailNames.isMissionControlOpen = { [weak self] in self?.missionControlLabel.isOpen ?? false }
        missionControlLabel.windowsCreated = { [weak self] in self?.thumbnailNames.checkSoon() }
        missionControlLabel.revealsName = { [weak self] in self?.thumbnailNames.reveal(on: $0) ?? {} }
        missionControlLabel.hideName = { [weak self] in self?.thumbnailNames.hide(on: $0) }
        switchHUD.isMissionControlOpen = { [weak self] in self?.missionControlLabel.isOpen ?? false }
        // A Space added in Mission Control gets its labels right away, to slide
        // in with it when you go there next.
        missionControlLabel.spacesChanged = { [weak self] in
            guard let self, !self.provisioner.isRunning else { return }
            self.thumbnailNames.update()
            let (spaces, current) = self.monitor.snapshot()
            self.desktopLabels.update(spaces: spaces, current: current, store: self.store)
            self.flashCoordinator.spacesDidChange(spaces)
        }
        missionControlLabel.thumbnailGrabbed = { [weak self] isGrabbed in
            guard let self else { return }
            guard isGrabbed else { self.spaceMoves.end(); return }
            guard !self.provisioner.isRunning else { return }
            self.spaceMoves.begin(self.labelWindows())
        }
        spaceMoves.onMove = { [weak self] in self?.spaceMoved($0) }
        missionControlLabel.didNotOpen = { [weak self] in self?.flashCoordinator.willNotRevealDesktops() }
        missionControlLabel.start()
        menuBarRightClick.start()
        menuBarToolTip.start()
        spaceSwitcher.isMissionControlOpen = { [weak self] in self?.missionControlLabel.isOpen ?? false }
        spaceSwitcher.willStep = { SpaceSwitcher.handOver() }
        spaceSwitcher.willOpen = { [weak self] in self?.monitor.refresh() } // which display has focus
        missionControlLabel.didOpen = { [weak self] in
            self?.flashCoordinator.missionControlDidOpen()
            self?.spaceSwitcher.missionControlDidOpen()
            self?.missionControlSlide.start()
            if MissionControlTree.isInWindowManager { self?.switchHUD.isBehindApps = true }
        }
        missionControlSlide.isPaused = { [weak self] in self?.missionControlLabel.awaitsThumbnails ?? false }
        missionControlSlide.labels = { [weak self] in
            (self?.desktopLabels.slidingLabels ?? []) + (self?.switchHUD.slidingLabels ?? [])
        }
        missionControlLabel.didClose = { [weak self] in
            self?.spaceSwitcher.missionControlDidClose()
            self?.missionControlSlide.stop()
            if MissionControlTree.isInWindowManager { self?.switchHUD.isBehindApps = false }
            self?.flashCoordinator.missionControlDidClose()
            // Spaces may have been added or removed there: give new ones their
            // labels once macOS reports the current Space reliably again.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated {
                    guard let self, !self.missionControlLabel.isOpen, !self.provisioner.isRunning else { return }
                    self.monitor.refresh()
                }
            }
        }
        spaceSwitcher.bar = missionControlLabel
        spaceSwitcher.switchTo = { [weak self] id in
            guard let self else { return }
            self.monitor.refresh()
            if let space = self.monitor.spaces.first(where: { $0.id == id }) { self.monitor.switchTo(space) }
        }
        spaceSwitcher.start()
        Publishers.CombineLatest(settings.$spaceSwitcherEnabled, settings.$spaceSwitcherShortcut)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.spaceSwitcher.apply() }
            .store(in: &cancellables)
        // Fullscreen Space names depend on this setting: refresh labels.
        settings.$nameFullscreenAfterApp
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateDesktopLabels() }
            .store(in: &cancellables)
        // Mission Control (used by Create Spaces Now) reports odd current Spaces:
        // pause the flash label while it runs, then resync without flashing.
        provisioner.$isRunning
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] running in
                guard let self else { return }
                if running {
                    self.flashCoordinator.suspend()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        MainActor.assumeIsolated {
                            self.monitor.refresh()
                            self.flashCoordinator.resume(spaces: self.monitor.spaces)
                        }
                    }
                }
            }
            .store(in: &cancellables)

        // Settings toggles apply live.
        settings.$showDesktopLabel
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.desktopLabels.isEnabled = enabled
                // The setter stores the value; publish happens before didSet, so update next turn.
                DispatchQueue.main.async { self.updateDesktopLabels() }
            }
            .store(in: &cancellables)
        settings.$desktopLabelOnTop
            .dropFirst()
            .receive(on: RunLoop.main) // after the new value is stored
            .sink { [weak self] _ in
                self?.desktopLabels.updateLevel()
                self?.updateDesktopLabels() // adds or drops fullscreen apps' labels
            }
            .store(in: &cancellables)
        if MissionControlTree.isInWindowManager { // the arrival labels' windows are as small as the names allow
            settings.$desktopPosition.map { _ in }
                .merge(with: settings.$flashSize.map { _ in })
                .dropFirst(2)
                .receive(on: RunLoop.main) // after the new value is stored
                .sink { [weak self] in self?.switchHUD.layOut() }
                .store(in: &cancellables)
        }
        settings.$desktopLabelOverFullscreen
            .dropFirst()
            .receive(on: RunLoop.main) // after the new value is stored
            .sink { [weak self] _ in self?.updateDesktopLabels() }
            .store(in: &cancellables)
        settings.$showFlash
            .dropFirst()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.switchHUD.isEnabled = enabled
                self.monitor.refresh()
                self.flashCoordinator.prepare(spaces: self.monitor.spaces)
            }
            .store(in: &cancellables)
        settings.$flashFullscreen
            .dropFirst()
            .receive(on: RunLoop.main) // after the new value is stored
            .sink { [weak self] _ in
                guard let self else { return }
                self.monitor.refresh()
                self.flashCoordinator.prepare(spaces: self.monitor.spaces)
            }
            .store(in: &cancellables)

        // Default Spaces: create missing ones at launch if asked to.
        if settings.createSpacesAtLaunch, !settings.defaultSpaces.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                Task { await self.provisioner.run() }
            }
        }
        Publishers.CombineLatest(monitor.$spaces, monitor.$current)
            .receive(on: RunLoop.main) // defer first pass until the app has launched
            .sink { [weak self] spaces, current in
                guard let self else { return }
                self.desktopLabels.update(spaces: spaces, current: current, store: self.store)
                self.flashCoordinator.spacesDidChange(spaces)
                self.thumbnailNames.start() // once there are Spaces and screens
                self.thumbnailNames.update()
            }
            .store(in: &cancellables)
        settings.objectWillChange
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main) // sliders send many
            .sink { [weak self] _ in self?.thumbnailNames.update() }
            .store(in: &cancellables)
        store.$profiles
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateDesktopLabels() }
            .store(in: &cancellables)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // New labels take a moment to show, so only if the old ones don't fit.
                guard let self, self.displayLayout.isChanging(to: DisplayLayout.current, at: CACurrentMediaTime()) else { return }
                self.desktopLabels.reset()
                self.flashCoordinator.screensDidChange()
                self.updateDesktopLabels()
            }
        }
        // Per-Space name labels. Each display switches Spaces on its own; moving
        // focus between displays is no switch. A display's first Space (at launch
        // or when it is connected) just gets its label prepared quietly.
        var shown: [String: SkyLight.SpaceID] = [:]
        monitor.$spaces
            .map { $0.filter(\.isCurrent) }
            .receive(on: RunLoop.main) // after launch, so windows can be created
            .sink { [weak self] current in
                guard let self else { return }
                let before = shown
                shown = Dictionary(current.map { ($0.displayUUID, $0.id) }, uniquingKeysWith: { $1 })
                for space in current where before[space.displayUUID] != space.id {
                    self.flashCoordinator.spaceDidChange(to: space, quiet: before[space.displayUUID] == nil)
                }
            }
            .store(in: &cancellables)
    }

    /// Re-reads the Spaces. Called when the menu opens.
    func refresh() {
        monitor.refresh()
        accessibilityTrusted = Accessibility.isTrusted
    }

    /// Our windows on every Space.
    private func labelWindows() -> [SkyLight.SpaceID: [CGWindowID]] {
        Dictionary(uniqueKeysWithValues: monitor.snapshot().spaces.map { space in
            (space.id, thumbnailNames.windows(on: space.id) + [desktopLabels.window(on: space.id), switchHUD.window(on: space.id)].compactMap { $0 })
        })
    }

    /// macOS 27: a Space was dropped on another display in Mission Control.
    private func spaceMoved(_ id: SkyLight.SpaceID) {
        desktopLabels.moved(id)
        switchHUD.moved(id)
        thumbnailNames.moved(id)
        // The large labels are not in the thumbnails: they can wait until it has landed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.missionControlLabel.spacesChanged()
                self.spaceMoves.setLabels(self.labelWindows())
            }
        }
    }

    private func updateDesktopLabels() {
        desktopLabels.update(spaces: monitor.spaces, current: monitor.current, store: store)
        flashCoordinator.spacesDidChange(monitor.spaces) // names and styles
        missionControlLabel.refresh()
        thumbnailNames.update()
    }
}
