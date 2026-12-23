import AppKit
import ApplicationServices
import os

/// Creates missing desktop Spaces and names them from Settings' default list.
///
/// macOS has no public API for adding a Space, so this drives Mission Control
/// through Accessibility: open it, press the Spaces bar's "add desktop" button
/// the needed number of times, close it. Closing a Space from the menu works
/// the same way; nothing else ever removes one. MissionControlGuard keeps a
/// stray click from closing Mission Control half way.
@MainActor
final class SpaceProvisioner: ObservableObject {
    @Published private(set) var status = ""
    @Published private(set) var isRunning = false

    private let monitor: SpaceMonitor
    private let store: SpaceStore
    private let settings = SettingsStore.shared
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "provisioner")

    init(monitor: SpaceMonitor, store: SpaceStore) {
        self.monitor = monitor
        self.store = store
    }

    /// Adds Spaces until each connected display has one desktop per default
    /// assigned to it, then names them.
    func run() async {
        guard !isRunning else { return }
        if let error = store.readError { report(error); return }
        let entries = settings.defaultSpaces
        guard !entries.isEmpty else { report("No default Spaces set."); return }
        isRunning = true
        defer { isRunning = false }

        monitor.refresh()
        var desktops = orderedDesktops()
        var plan = makePlan(entries, desktops: desktops)
        let missing = plan.missing
        var incomplete = false
        if !missing.isEmpty {
            guard Accessibility.isTrusted else {
                report("Can't add Spaces: AltSpaces needs Accessibility access (System Settings → Privacy & Security → Accessibility).")
                return
            }
            let total = missing.values.reduce(0, +)
            report("Adding \(total) Space\(total == 1 ? "" : "s")…")
            let added = await addSpaces(missing)
            try? await Task.sleep(for: .seconds(1))
            monitor.refresh()
            desktops = orderedDesktops()
            plan = makePlan(entries, desktops: desktops)
            incomplete = added < total
        }
        let named = store.apply(entries, to: desktops, using: plan, overwrite: settings.overwriteNames)
        if let error = store.writeError { report(error); return }
        if incomplete { return } // Keep the reason Mission Control stopped.
        let absent = plan.absent.map { "Display \($0)" }.formatted(.list(type: .and))
        report("Done: \(desktops.count) desktop Spaces" + (named > 0 ? ", \(named) named." : ".")
               + (absent.isEmpty ? "" : " Skipped the defaults for \(absent) (not connected)."))
    }

    /// All desktops in macOS's numbering, across displays.
    private func orderedDesktops() -> [SpaceInfo] {
        monitor.spaces
            .filter { $0.kind == .desktop }
            .sorted { $0.index < $1.index }
    }

    private func makePlan(_ entries: [DefaultSpace], desktops: [SpaceInfo]) -> DefaultSpacePlan {
        DefaultSpacePlan(entries: entries.map(\.display), desktops: desktops.map(\.displayNumber),
                         connected: Set(monitor.spaces.map(\.displayNumber)))
    }

    // MARK: Mission Control automation

    /// Adds Spaces, by display number. Returns how many were added.
    ///
    /// Each press is checked against the window server's list. If Mission
    /// Control closed on the way (or a press did nothing) it is opened again
    /// and the rest added, at most `maxRetries` times.
    private func addSpaces(_ counts: [Int: Int]) async -> Int {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            report("Can't add Spaces: the Dock isn't running.")
            return 0
        }
        let total = counts.values.reduce(0, +)
        let ids = displayIDs()
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        let guardUp = MissionControlGuard()
        guardUp.begin(total == 1 ? "Adding a Space…" : "Adding \(total) Spaces…")
        defer { guardUp.end() }

        var added = 0, retries = 0, missingButton: [Int] = []
        var stopped: String?
        adding: for (display, count) in counts.sorted(by: { $0.key < $1.key }) {
            // Counted against the window server, so a press that lands late is never repeated.
            let start = desktopCount(on: display), target = start + count
            defer { added += desktopCount(on: display) - start }
            while desktopCount(on: display) < target {
                if guardUp.isCancelled { stopped = "cancelled"; break adding }
                guard let button = await openAndFind(on: display, ids: ids, in: root, cancel: guardUp, find: Self.findAddButton) else {
                    if guardUp.isCancelled { stopped = "cancelled"; break adding }
                    missingButton.append(display)
                    continue adding
                }
                let before = desktopCount(on: display)
                _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
                guard await !waitForDesktops(on: display, toReach: before + 1) else { continue }
                guard retries < Self.maxRetries else { stopped = "Mission Control stopped responding"; break adding }
                retries += 1
                Self.log.notice("add on display \(display, privacy: .public) didn't land, retry \(retries, privacy: .public)")
            }
        }
        try? await Task.sleep(for: .milliseconds(200))
        closeMissionControl(in: root)
        if !missingButton.isEmpty {
            let without = missingButton.sorted().map { "Display \($0)" }.formatted(.list(type: .and))
            report("Added \(added) of \(total) Spaces: couldn't find Mission Control's \"add desktop\" button on \(without).")
        } else if let stopped {
            report("Added \(added) of \(total) Spaces; \(stopped).")
        }
        Self.log.notice("added \(added, privacy: .public) of \(total, privacy: .public) Spaces, \(retries, privacy: .public) retries")
        return added
    }

    private static let maxRetries = 2

    /// Opens Mission Control if it isn't open and returns the element `find`
    /// picks in the display's part of it. Waits up to ~2 s.
    private func openAndFind(on display: Int, ids: [Int: CGDirectDisplayID]?, in root: AXUIElement,
                             cancel: MissionControlGuard, find: (AXUIElement) -> AXUIElement?) async -> AXUIElement? {
        if Self.findList(in: root) == nil { Self.openMissionControl() }
        for _ in 0..<40 where !cancel.isCancelled {
            if let found = Self.missionControl(in: root, on: ids?[display], of: ids).flatMap(find) { return found }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private func desktopCount(on display: Int) -> Int {
        monitor.snapshot().spaces.filter { $0.kind == .desktop && $0.displayNumber == display }.count
    }

    /// Polls the window server until the display has `count` desktops, for up to ~1.5 s.
    private func waitForDesktops(on display: Int, toReach count: Int) async -> Bool {
        for _ in 0..<30 {
            if desktopCount(on: display) >= count { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return desktopCount(on: display) >= count
    }

    /// Opening Mission Control toggles it, so only do that while it is open.
    private func closeMissionControl(in root: AXUIElement) {
        if Self.findList(in: root) != nil { Self.openMissionControl() }
    }

    // MARK: Closing a Space

    /// macOS keeps at least one desktop on every display.
    func canClose(_ space: SpaceInfo) -> Bool {
        if space.kind == .fullscreen { return true }
        guard space.kind == .desktop else { return false }
        return monitor.spaces.lazy
            .filter { $0.kind == .desktop && $0.displayUUID == space.displayUUID }
            .prefix(2).count == 2
    }

    /// Presses the Space's own close button in Mission Control, so macOS does
    /// the rest: a desktop's windows move to another one, a fullscreen app
    /// leaves fullscreen. Returns what went wrong, nil if the Space is closed.
    func close(_ space: SpaceInfo) async -> String? {
        guard !isRunning else { return "AltSpaces is still working on your Spaces. Try again in a moment." }
        guard Accessibility.isTrusted else {
            return "AltSpaces needs Accessibility access (System Settings → Privacy & Security → Accessibility)."
        }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return "The Dock isn't running."
        }
        isRunning = true
        defer { isRunning = false }
        monitor.refresh()
        guard canClose(space) else { return "macOS keeps at least one desktop on every display." }

        let ids = displayIDs()
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        let guardUp = MissionControlGuard()
        guardUp.begin(space.kind == .fullscreen ? "Leaving fullscreen…" : "Closing Space…")
        defer { guardUp.end() }
        var thumbnail: AXUIElement?
        var closed = false
        var attempt = 0
        while !closed, !guardUp.isCancelled, attempt <= Self.maxRetries {
            attempt += 1
            thumbnail = await openAndFind(on: space.displayNumber, ids: ids, in: root, cancel: guardUp) { part in
                Self.findList(in: part).flatMap { Self.thumbnail(of: space, in: $0, spaces: self.monitor.snapshot().spaces) }
            }
            guard let thumbnail else { break } // not there, or the bar doesn't match: never guess
            // Its result says little: the Dock may answer late. Look for the Space instead.
            AXUIElementPerformAction(thumbnail, "AXRemoveDesktop" as CFString)
            for _ in 0..<30 where !closed {
                try? await Task.sleep(for: .milliseconds(100))
                closed = !monitor.snapshot().spaces.contains { $0.id == space.id }
            }
        }
        try? await Task.sleep(for: .milliseconds(200))
        closeMissionControl(in: root)
        try? await Task.sleep(for: .milliseconds(500))
        monitor.refresh()
        Self.log.notice("close Space \(space.id, privacy: .public): found \(thumbnail != nil, privacy: .public), closed \(closed, privacy: .public)")
        if closed { return nil }
        if guardUp.isCancelled { return "Cancelled." }
        return thumbnail == nil ? "Couldn't find it in Mission Control." : "macOS didn't close it."
    }

    /// Switches via the target display's AX thumbnail without moving the pointer.
    static func selectInMissionControl(_ space: SpaceInfo, reload: () -> [SpaceInfo]) async -> Bool {
        guard Accessibility.isTrusted, let display = Displays.id(of: space.displayUUID),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return false }

        let root = AXUIElementCreateApplication(dock.processIdentifier)
        let displays = [space.displayNumber: display]
        let openedHere = findList(in: root) == nil
        if openedHere { openMissionControl() }
        defer {
            if openedHere, !Task.isCancelled, findList(in: root) != nil { openMissionControl() }
        }

        for _ in 0..<40 {
            guard !Task.isCancelled else { return false }
            if let part = missionControl(in: root, on: display, of: displays),
               let list = findList(in: part),
               let thumbnail = thumbnail(of: space, in: list, spaces: reload()) {
                AXUIElementPerformAction(thumbnail, kAXPressAction as CFString)
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return false }
                    if reload().contains(where: { $0.id == space.id && $0.isCurrent }) { return true }
                }
                return false
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// The Space's thumbnail, only if the bar clearly matches the window
    /// server's list: the wrong Space must never be closed.
    private static func thumbnail(of space: SpaceInfo, in list: AXUIElement, spaces: [SpaceInfo]) -> AXUIElement? {
        let spaces = spaces.filter { $0.displayUUID == space.displayUUID && ($0.kind == .desktop || $0.kind == .fullscreen) }
        let thumbnails = Self.children(list)
        guard thumbnails.count == spaces.count, let index = spaces.firstIndex(where: { $0.id == space.id }) else { return nil }
        // Desktops are titled "Desktop 2" (in the user's language).
        if space.kind == .desktop, let title = Self.string(thumbnails[index], kAXTitleAttribute),
           let number = Int(title.reversed().prefix { $0.isNumber }.reversed().map(String.init).joined()) {
            let onDisplay = spaces[...index].filter { $0.kind == .desktop }.count
            guard number == spaces[index].index || number == onDisplay else { return nil }
        }
        return thumbnails[index]
    }

    /// Mission Control's part for a display ("mc.display"), or everything it has
    /// with a single display. The elements inside can't tell which display they
    /// are on: a Spaces bar that isn't expanded sits outside of its display.
    private static func missionControl(in dock: AXUIElement, on display: CGDirectDisplayID?,
                                       of all: [Int: CGDirectDisplayID]?) -> AXUIElement? {
        guard all != nil else { return dock }
        guard let display else { return nil }
        return first(in: dock, depth: 4) { element in
            guard string(element, kAXIdentifierAttribute) == "mc.display" else { return false }
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXDisplayID" as CFString, &value) == .success, let id = value as? NSNumber {
                return id.uint32Value == display
            }
            return frame(element)?.origin == CGDisplayBounds(display).origin
        }
    }

    private static func findList(in root: AXUIElement) -> AXUIElement? {
        first(in: root, depth: 6) { string($0, kAXIdentifierAttribute) == "mc.spaces.list" }
    }

    /// The first element that fits, nearest to the root.
    private static func first(in root: AXUIElement, depth: Int, where fits: (AXUIElement) -> Bool) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        while !queue.isEmpty {
            let (element, level) = queue.removeFirst()
            if fits(element) { return element }
            if level < depth { queue += children(element).map { ($0, level + 1) } }
        }
        return nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    /// The displays by number; nil with a single one.
    private func displayIDs() -> [Int: CGDirectDisplayID]? {
        let uuids = Dictionary(monitor.spaces.map { ($0.displayNumber, $0.displayUUID) }, uniquingKeysWith: { a, _ in a })
        guard uuids.count > 1 else { return nil }
        return uuids.compactMapValues { uuid in
            Displays.id(of: uuid)
        }
    }

    private static func openMissionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Finds the Spaces bar's add button: identifier "mc.spaces.add" where the
    /// Dock provides it, otherwise a button whose description mentions adding a desktop.
    private static func findAddButton(in root: AXUIElement) -> AXUIElement? {
        first(in: root, depth: 8) { string($0, kAXIdentifierAttribute) == "mc.spaces.add" }
            ?? first(in: root, depth: 8) { element in
                guard string(element, kAXRoleAttribute) == kAXButtonRole else { return false }
                let text = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
                    .compactMap { string(element, $0)?.lowercased() }.joined(separator: " ")
                return text.contains("add desktop") || text.contains("add space")
            }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        var rect = CGRect.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin)
        AXValueGetValue(size as! AXValue, .cgSize, &rect.size)
        return rect
    }

    private func report(_ message: String) {
        status = message
        Self.log.notice("\(message, privacy: .public)")
    }
}
