import AppKit
import Combine
import os

/// Publishes the list of Spaces and the active Space, refreshing whenever
/// macOS reports a Space change.
@MainActor
final class SpaceMonitor: ObservableObject {
    @Published private(set) var spaces: [SpaceInfo] = []
    @Published private(set) var current: SpaceInfo?
    /// Where a display is sliding to, before macOS reports it there, by display.
    @Published private(set) var heading: [String: SkyLight.SpaceID] = [:]

    /// The Spaces, with the ones displays are sliding to as current.
    var shownSpaces: [SpaceInfo] {
        guard !heading.isEmpty else { return spaces }
        return spaces.map { space in
            guard let to = heading[space.displayUUID] else { return space }
            var shown = space
            shown.isCurrent = space.id == to
            return shown
        }
    }
    /// The current Space, or where its display is sliding to.
    var shownCurrent: SpaceInfo? {
        guard let current, let to = heading[current.displayUUID] else { return current }
        return spaces.first { $0.id == to } ?? current
    }

    private let slides = SpaceSlideWatcher()
    /// True while Mission Control is open: Spaces move about there in other ways.
    var ignoresSlides: () -> Bool = { false }
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "slide")

    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []

    init() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        // Displays connecting/disconnecting reshuffle Spaces.
        appObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        slides.onChange = { [weak self] display, space in self?.slide(display, to: space) }
        refresh()
    }

    /// A display is sliding to a Space, or has come to rest (nil).
    private func slide(_ display: String, to space: SkyLight.SpaceID?) {
        if ignoresSlides() {
            if !heading.isEmpty { heading = [:] }
            return
        }
        Self.log.notice("sliding to \(space.map(String.init) ?? "rest", privacy: .public)")
        if let space {
            if heading[display] != space { heading[display] = space }
            return
        }
        // Arrived: macOS reports it a moment later. Keep showing where it went until then.
        guard let to = heading[display] else { return }
        func check(_ tries: Int) {
            guard heading[display] == to else { return }
            refresh()
            let there = spaces.first { $0.displayUUID == display && $0.isCurrent }?.id
            if there == to || tries == 0 {
                heading[display] = nil
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { MainActor.assumeIsolated { check(tries - 1) } }
            }
        }
        check(40)
    }

    deinit {
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func refresh() {
        let (spaces, current) = snapshot()
        (self.spaces, self.current) = (spaces, current)
        // A slide that ended where it is now is over.
        for (display, to) in heading where spaces.contains(where: { $0.id == to && $0.isCurrent && $0.displayUUID == display }) {
            heading[display] = nil
        }
        slides.watch(Dictionary(grouping: spaces, by: \.displayUUID).compactMap { display, spaces in
            spaces.first(where: \.isCurrent).map { SpaceSlideWatcher.Display(uuid: display, current: $0.id, spaces: spaces.map(\.id)) }
        })
    }

    /// Reads the Spaces without publishing them (Mission Control's overlay
    /// follows Spaces being added while it is open).
    func snapshot() -> (spaces: [SpaceInfo], current: SpaceInfo?) {
        var result: [SpaceInfo] = []
        var active: SpaceInfo?

        var desktopIndex = 0 // macOS numbers desktops across displays, not per display
        let displays = SkyLight.managedDisplaySpaces()
        let uuids = displays.map { $0["Display Identifier"] as? String ?? "Main" }
        let main = Self.mainDisplayUUID()
        let numbered = Displays.numbered(uuids, main: main) { Displays.id(of: $0).map(CGDisplayBounds) }
        for (display, displayUUID) in zip(displays, uuids) {
            let currentDict = display["Current Space"] as? [String: Any]
            let currentID = (currentDict?["ManagedSpaceID"] as? NSNumber)?.uint64Value
                ?? SkyLight.currentSpace(displayUUID: displayUUID)

            for raw in display["Spaces"] as? [[String: Any]] ?? [] {
                guard let id = (raw["ManagedSpaceID"] as? NSNumber)?.uint64Value
                        ?? (raw["id64"] as? NSNumber)?.uint64Value
                else { continue }
                let kind = SpaceInfo.Kind(rawType: (raw["type"] as? NSNumber)?.intValue ?? 0)
                if kind == .desktop { desktopIndex += 1 }
                let info = SpaceInfo(
                    id: id,
                    uuid: raw["uuid"] as? String ?? "space-\(id)",
                    kind: kind,
                    displayUUID: displayUUID,
                    displayNumber: (numbered.firstIndex(of: displayUUID) ?? 0) + 1,
                    index: kind == .desktop ? desktopIndex : 0,
                    isCurrent: id == currentID,
                    appPIDs: kind == .fullscreen ? Self.appPIDs(raw) : []
                )
                result.append(info)
                // Prefer the display that holds the key window as "the" current Space.
                if info.isCurrent, active == nil || isMainDisplay(displayUUID) { active = info }
            }
        }

        return (result, active)
    }

    /// Owning apps of a fullscreen Space: one per tile in split view, else the
    /// Space's own "pid".
    private static func appPIDs(_ raw: [String: Any]) -> [pid_t] {
        let tiles = ((raw["TileLayoutManager"] as? [String: Any])?["TileSpaces"] as? [[String: Any]]) ?? []
        var pids: [pid_t] = []
        for tile in tiles {
            if let pid = (tile["pid"] as? NSNumber)?.int32Value, !pids.contains(pid) { pids.append(pid) }
        }
        if pids.isEmpty, let pid = (raw["pid"] as? NSNumber)?.int32Value { pids = [pid] }
        return pids
    }

    func switchTo(_ space: SpaceInfo) {
        refresh()
        SpaceSwitcher.switchTo(space, in: spaces) { [weak self] in self?.snapshot().spaces ?? [] }
    }

    private static func mainDisplayUUID() -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID())?.takeRetainedValue() else { return "" }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The display with the key window.
    private func isMainDisplay(_ displayUUID: String) -> Bool {
        guard let screen = NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return false }
        return (CFUUIDCreateString(nil, uuid) as String).caseInsensitiveCompare(displayUUID) == .orderedSame
    }
}
