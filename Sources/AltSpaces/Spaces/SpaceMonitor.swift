import AppKit
import Combine

/// Publishes the list of Spaces and the active Space, refreshing whenever
/// macOS reports a Space change.
@MainActor
final class SpaceMonitor: ObservableObject {
    @Published private(set) var spaces: [SpaceInfo] = []
    @Published private(set) var current: SpaceInfo?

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
        refresh()
    }

    deinit {
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func refresh() {
        let (spaces, current) = snapshot()
        (self.spaces, self.current) = (spaces, current)
    }

    /// Reads the Spaces without publishing them (Mission Control's overlay
    /// follows Spaces being added while it is open).
    func snapshot() -> (spaces: [SpaceInfo], current: SpaceInfo?) {
        var result: [SpaceInfo] = []
        var active: SpaceInfo?

        var desktopIndex = 0 // macOS numbers desktops across displays, not per display
        let displays = SkyLight.managedDisplaySpaces()
        let uuids = displays.map { $0["Display Identifier"] as? String ?? "Main" }
        let main = Displays.uuid(of: CGMainDisplayID()) ?? ""
        let focused = displays.count > 1 ? Displays.uuid(of: NSScreen.main) : nil
        let numbered = Displays.numbered(uuids, main: main) { Displays.id(of: $0).map(CGDisplayBounds) }
        for (display, displayUUID) in zip(displays, uuids) {
            let displayNumber = (numbered.firstIndex(of: displayUUID) ?? 0) + 1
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
                    displayNumber: displayNumber,
                    index: kind == .desktop ? desktopIndex : 0,
                    isCurrent: id == currentID,
                    appPIDs: kind == .fullscreen ? Self.appPIDs(raw) : []
                )
                result.append(info)
                // Prefer the display that holds the key window as "the" current Space.
                if info.isCurrent, active == nil || focused?.caseInsensitiveCompare(displayUUID) == .orderedSame { active = info }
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
}
