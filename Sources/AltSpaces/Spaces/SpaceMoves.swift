import AppKit
import os

/// Notices a Space that is dropped on another display in Mission Control on
/// macOS 27, before its thumbnail is drawn there.
///
/// Its windows go along, so the thumbnail would show the name as it was: laid
/// out for the display it came from, and with its number there. The list of
/// Spaces is read far too seldom for that, so while a thumbnail may be dragged,
/// the window server is asked all the time where each Space is (0.03 ms each),
/// and the labels of one that moved are hidden without waiting for the main
/// thread.
final class SpaceMoves: @unchecked Sendable {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "spacemoves")

    struct Server: Sendable {
        var display: @Sendable (SkyLight.SpaceID) -> String? = { SkyLight.display(ofSpace: $0) }
        var hide: @Sendable ([CGWindowID]) -> Void = { SkyLight.hideWindows($0) }
    }
    private let server: Server
    /// How long a drop may take to come through.
    private let patience: Double
    init(server: Server = Server(), patience: Double = 1.5) { (self.server, self.patience) = (server, patience) }

    /// A Space is on another display now, and its labels are hidden.
    var onMove: @MainActor (SkyLight.SpaceID) -> Void = { _ in }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.altspaces.spacemoves", qos: .userInteractive)
    private var labels: [SkyLight.SpaceID: [CGWindowID]] = [:]
    private var displays: [SkyLight.SpaceID: String] = [:]
    /// Counts runs, so a look planned in an earlier one is dropped.
    private var run = 0
    private var isOn = false
    private var until: CFTimeInterval = .infinity

    var isWatching: Bool { lock.withLock { isOn } }

    /// A thumbnail may be dragged from now on. `labels`: every Space, with our windows on it.
    @MainActor func begin(_ labels: [SkyLight.SpaceID: [CGWindowID]]) {
        let run = lock.withLock { () -> Int? in
            self.labels = labels
            until = .infinity
            guard !isOn else { return nil }
            isOn = true
            displays = [:]
            self.run += 1
            return self.run
        }
        if let run { queue.async { [self] in look(run) } }
    }

    /// Other windows have taken the place of some.
    @MainActor func setLabels(_ labels: [SkyLight.SpaceID: [CGWindowID]]) { lock.withLock { self.labels = labels } }

    /// It was let go.
    @MainActor func end() { lock.withLock { until = min(until, CACurrentMediaTime() + patience) } }

    private func look(_ run: Int) {
        guard let labels = lock.withLock({ () -> [SkyLight.SpaceID: [CGWindowID]]? in
            guard isOn, self.run == run else { return nil }
            if CACurrentMediaTime() > until { isOn = false; return nil }
            return self.labels
        }) else { return }
        for id in labels.keys {
            guard let now = server.display(id) else { continue }
            let before = lock.withLock { () -> String? in defer { displays[id] = now }; return displays[id] }
            guard let before, before != now else { continue }
            // The latest there are.
            let windows = lock.withLock { self.labels[id] ?? [] }
            if !windows.isEmpty { server.hide(windows) }
            Self.log.notice("Space \(id) went to another display \(Self.sinceRelease, privacy: .public) ms after the button, \(windows.count) labels hidden")
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onMove(id) } }
        }
        queue.asyncAfter(deadline: .now() + 0.004) { [self] in look(run) }
    }

    /// Milliseconds since the mouse button was let go.
    static var sinceRelease: Int { Int(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp) * 1000) }
}
