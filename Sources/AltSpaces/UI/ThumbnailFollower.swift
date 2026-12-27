import AppKit
import QuartzCore
import os

/// Knows Mission Control's thumbnails on macOS 27, and puts the highlight around
/// one of them.
///
/// There every thumbnail is a window of WindowManager, and the window server
/// tells where it is at any moment. (The names are part of the thumbnails, see
/// ThumbnailNames.) What we draw over a moving thumbnail trails it by a frame or
/// two, so the highlight waits until they have come to rest after opening. From
/// then on it stays until Mission Control closes, and goes along if they move.
final class ThumbnailFollower: @unchecked Sendable {
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "missioncontrol")

    struct Thumbnail: Equatable {
        let id: CGWindowID
        /// Global, origin at the top left. Its middle is exact, its edges are rounded outward.
        var frame: CGRect
        /// Being dragged: in front of the other thumbnails.
        var isLifted: Bool
        /// Where it shows its Space.
        var picture: CGRect { MissionControlTree.picture(in: frame) }
    }

    /// A highlight to place, in a layer whose origin is the top left of `area`.
    struct Label {
        let layer: CALayer
        let area: CGRect
        /// Where the thumbnail's picture will come to rest (its middle, in the
        /// layer). They may stop for a moment on the way there.
        let place: CGPoint
    }

    /// Called on the main thread when thumbnails came or went.
    var onChange: @MainActor () -> Void = {}

    /// A display showing the fullscreen Space that Mission Control was opened from.
    struct Cover {
        let area: CGRect
        /// Called, on another thread, once that has all but shrunk to a thumbnail.
        let onShrunk: @Sendable () -> Void
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.altspaces.thumbnails", qos: .userInteractive)
    private var thumbnails: [CGWindowID: Thumbnail] = [:]
    /// The Spaces shown below the bar, by their wallpaper or, if fullscreen, a
    /// window like it. That one shrinks into its thumbnail in front of the bar.
    private var fronts: [CGWindowID: CGRect] = [:]
    private var labels: [CGWindowID: Label] = [:]
    /// Displays whose fullscreen Space has yet to shrink, and until when at most.
    private var covered: [(cover: Cover, until: CFTimeInterval)] = []
    /// The displays whose Space shrinks as Mission Control opens, and when it opened.
    private var homes: [CGRect] = []
    private var startedAt: CFTimeInterval = 0
    /// When a thumbnail last moved, came or went.
    private var movedAt: CFTimeInterval = 0
    /// The thumbnails have come to rest since Mission Control opened.
    private var hasSettled = false
    private var isShown = false
    /// How far each thumbnail will have moved on by the time a frame shows it,
    /// and when they were last looked at.
    private var leads: [CGWindowID: CGVector] = [:]
    private var lookedAt: CFTimeInterval = 0
    private var owner: pid_t = 0
    /// Counts runs, so a look planned in an earlier one is dropped.
    private var run = 0
    private var isOn = false
    private var hasHighlight = false
    private var awakeUntil: CFTimeInterval = 0

    // MARK: From the main thread

    var isRunning: Bool { lock.withLock { isOn } }
    var current: [Thumbnail] { lock.withLock { Array(thumbnails.values) } }

    /// Mission Control opened. `covered`: the displays that show a fullscreen
    /// Space until it has shrunk.
    @MainActor func start(covered: [Cover]) {
        guard let owner = MissionControlTree.owner?.processIdentifier else { return }
        let now = CACurrentMediaTime()
        let run = lock.withLock {
            forget()
            self.owner = owner
            self.covered = covered.map { ($0, now + 0.8) }
            homes = covered.map(\.area)
            (isOn, startedAt, movedAt, awakeUntil) = (true, now, now, now + 0.5)
            self.run += 1
            return self.run
        }
        queue.async { [self] in look(run) }
    }

    /// Whatever hasn't shrunk by now never will.
    func uncover() { lock.withLock { covered = [] } }

    func stop() {
        lock.withLock {
            forget()
            isOn = false
            run += 1
        }
    }

    private func forget() {
        for label in labels.values { label.layer.isHidden = true }
        (hasSettled, isShown) = (false, false)
        thumbnails = [:]
        fronts = [:]
        labels = [:]
        covered = []
        passedOver = []
    }

    /// Whether there is a highlight to place at all.
    var isHighlighting: Bool {
        get { lock.withLock { hasHighlight } }
        set {
            let run = lock.withLock { () -> Int? in
                guard hasHighlight != newValue else { return nil }
                hasHighlight = newValue
                draw()
                return isOn && newValue ? self.run : nil
            }
            // Not only at the next look, which may be a while.
            if let run { queue.async { [self] in look(run, isExtra: true) } }
        }
    }

    /// Which layer goes with which thumbnail.
    func setLabels(_ new: [CGWindowID: Label]) {
        lock.withLock {
            guard new.count != labels.count || new.contains(where: { labels[$0.key]?.layer !== $0.value.layer || labels[$0.key]?.place != $0.value.place }) else { return }
            labels = new
            draw()
        }
    }

    // MARK: Looking

    /// Looks where the thumbnails are, and plans the next look: every frame only
    /// for a highlight or a Space that shrinks.
    private func look(_ run: Int, isExtra: Bool = false) {
        guard lock.withLock({ isOn && self.run == run }) else { return }
        read()
        guard !isExtra else { return }
        let pause = lock.withLock { () -> Double in
            if !covered.isEmpty { return 0.008 }
            if hasHighlight { return CACurrentMediaTime() - movedAt < 0.1 ? 0.008 : 0.016 }
            return CACurrentMediaTime() < awakeUntil ? 0.03 : 0.06
        }
        queue.asyncAfter(deadline: .now() + pause) { [self] in look(run) }
    }

    /// Windows on screen that turned out to be something else, and when all were
    /// last looked into: one may have changed its level.
    private var passedOver: Set<CGWindowID> = []
    private var describedAt: CFTimeInterval = 0

    private func read() {
        let now = CACurrentMediaTime()
        let (owner, before, beforeFronts, passed) = lock.withLock { (self.owner, thumbnails, fronts, passedOver) }
        let ids = Self.windowsOnScreen(), there = Set(ids)
        let inFull = now - describedAt > 0.25 || CGEventSource.buttonState(.combinedSessionState, button: .left)
        if inFull { describedAt = now }
        // What is known already takes no more than a look at its place.
        let new = ids.filter { inFull || (before[$0] == nil && beforeFronts[$0] == nil && !passed.contains($0)) }
        var (found, foundFronts) = Self.sort(Self.describe(new).filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == owner })
        let others = new.filter { found[$0] == nil && foundFronts[$0] == nil }
        if !inFull {
            for (id, old) in before where there.contains(id) {
                found[id] = Thumbnail(id: id, frame: SkyLight.frame(ofWindow: id) ?? old.frame, isLifted: old.isLifted)
            }
            for (id, old) in beforeFronts where there.contains(id) { foundFronts[id] = SkyLight.frame(ofWindow: id) ?? old }
        }
        let changed = lock.withLock { () -> Bool in
            guard isOn, self.owner == owner else { return false }
            passedOver = inFull ? Set(others) : passedOver.union(others)
            if found != before { movedAt = now }
            let frames = min(Self.lead / max(now - lookedAt, 0.004), 2)
            leads = found.compactMapValues { new in
                guard let old = before[new.id]?.frame, old.origin != new.frame.origin else { return nil }
                return CGVector(dx: (new.frame.midX - old.midX) * frames, dy: (new.frame.midY - old.midY) * frames)
            }
            lookedAt = now
            (thumbnails, fronts) = (found, foundFronts)
            covered.removeAll { cover, until in
                let isDone = Self.hasShrunk(in: cover.area, fronts: foundFronts.values, thumbnails: found.values)
                if isDone { cover.onShrunk() }
                return isDone || now > until
            }
            draw()
            return Set(found.keys) != Set(before.keys)
        }
        if changed { DispatchQueue.main.async { MainActor.assumeIsolated { self.onChange() } } }
    }

    /// Whether a Space of this display is nearly as small as a thumbnail. (The
    /// last bit takes it 0.3 s.)
    static func hasShrunk(in area: CGRect, fronts: some Sequence<CGRect>, thumbnails: some Sequence<Thumbnail>) -> Bool {
        guard let width = thumbnails.first(where: { area.intersects($0.frame) })?.picture.width else { return false }
        return fronts.contains { area.intersects($0) && $0.width <= width * 2 }
    }

    private typealias WindowListCreateFn = @convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?
    private static let windowListCreate = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreate")
        .map { unsafeBitCast($0, to: WindowListCreateFn.self) }

    private static func windowsOnScreen() -> [CGWindowID] {
        // Swift can't call it by name.
        guard let list = windowListCreate, let array = list(CGWindowListOption.optionOnScreenOnly.rawValue, kCGNullWindowID)?.takeRetainedValue() else {
            let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return infos.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        }
        return (0..<CFArrayGetCount(array)).map { CGWindowID(UInt(bitPattern: CFArrayGetValueAtIndex(array, $0))) }
    }

    private static func describe(_ ids: [CGWindowID]) -> [[String: Any]] {
        guard !ids.isEmpty else { return [] }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &pointers, pointers.count, nil) else { return [] }
        return CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] ?? []
    }

    private static func sort(_ infos: [[String: Any]]) -> (thumbnails: [CGWindowID: Thumbnail], fronts: [CGWindowID: CGRect]) {
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        var thumbnails: [CGWindowID: Thumbnail] = [:], fronts: [CGWindowID: CGRect] = [:]
        for info in infos {
            guard info[kCGWindowIsOnscreen as String] as? Bool == true,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String],
                  let frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { continue }
            switch layer {
            case 15, 16: thumbnails[id] = Thumbnail(id: id, frame: frame, isLifted: layer == 16)
            case ...(desktop + 1): fronts[id] = frame // a fullscreen Space's; desktops' are below that
            default: break
            }
        }
        return (thumbnails, fronts)
    }

    // MARK: Drawing (with the lock held)

    /// From looking to the frame that shows it, about.
    private static let lead: CFTimeInterval = 0.008

    private func draw() {
        if !hasSettled, hasHighlight { hasSettled = isAtRest() }
        let shows = hasHighlight && hasSettled
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, label) in labels {
            // A thumbnail that is gone may be back as another window any moment.
            if shows, let picture = thumbnails[id]?.picture {
                let lead = leads[id] ?? .zero
                label.layer.position = CGPoint(x: picture.midX - label.area.minX + lead.dx, y: picture.midY - label.area.minY + lead.dy)
            }
            label.layer.isHidden = !shows
        }
        CATransaction.commit()
        CATransaction.flush()
        if shows != isShown {
            isShown = shows
            Self.log.notice("highlight \(shows ? "shown" : "hidden", privacy: .public)")
        }
    }

    /// All thumbnails are where they will stay. They may stop for a moment on
    /// the way there.
    private func isAtRest() -> Bool {
        let now = CACurrentMediaTime()
        guard now - movedAt > 0.05, covered.isEmpty, !labels.isEmpty else { return false }
        let areInPlace = labels.allSatisfy { id, label in
            guard let picture = thumbnails[id]?.picture else { return false }
            return abs(picture.midX - label.area.minX - label.place.x) < 2 && abs(picture.midY - label.area.minY - label.place.y) < 2
        }
        // The last points a fullscreen Space shrinks by take it 0.3 s: not worth waiting.
        return areInPlace && (now - startedAt > 1 || !homes.contains { Self.isShrinking(in: $0, fronts: fronts.values, thumbnails: thumbnails.values) })
    }

    /// Whether a Space of this display is still clearly larger than its thumbnail.
    static func isShrinking(in area: CGRect, fronts: some Sequence<CGRect>, thumbnails: some Sequence<Thumbnail>) -> Bool {
        guard let width = thumbnails.first(where: { area.intersects($0.frame) })?.picture.width else { return false }
        return fronts.contains { area.intersects($0) && $0.width < area.width - 1 && $0.width > width + 8 }
    }
}

/// Finds out which thumbnail window shows which item of a Spaces bar. Windows
/// don't say, but a window keeps its Space for as long as it exists.
enum ThumbnailPairing {
    struct Item {
        let key: Int
        /// Where the thumbnail's picture is or will end up.
        let rect: CGRect
    }

    /// The windows that belong to a bar, from left to right. It slides in from
    /// above its display, so they may be on the one above that.
    static func windows(_ all: [ThumbnailFollower.Thumbnail], in area: CGRect) -> [ThumbnailFollower.Thumbnail] {
        all.filter { $0.frame.midX >= area.minX && $0.frame.midX < area.maxX
            && $0.frame.midY > area.minY - 250 && $0.frame.midY < area.minY + area.height / 2 }
            .sorted { $0.frame.midX < $1.frame.midX }
    }

    /// Adds pairs for one bar. `known` ones stay. The rest go by their order if
    /// there are as many windows as items, else by place, else they wait: no
    /// name is better than a wrong one. `gone`: items whose window is gone, so
    /// they are about to go too.
    static func pair(_ windows: [ThumbnailFollower.Thumbnail], with items: [Item], known: [CGWindowID: Int], gone: Set<Int>) -> [CGWindowID: Int] {
        let taken = Set(known.values)
        let freeWindows = windows.filter { known[$0.id] == nil }
        let freeItems = items.filter { !taken.contains($0.key) && !gone.contains($0.key) }.sorted { $0.rect.midX < $1.rect.midX }
        var pairs = known
        if freeWindows.count == freeItems.count {
            for (window, item) in zip(freeWindows, freeItems) { pairs[window.id] = item.key }
        } else {
            for item in freeItems {
                let there = freeWindows.filter { abs($0.picture.midX - item.rect.midX) <= 2 && abs($0.picture.midY - item.rect.midY) <= 2 }
                if there.count == 1 { pairs[there[0].id] = item.key }
            }
        }
        return pairs
    }
}
