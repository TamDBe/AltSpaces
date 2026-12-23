import AppKit
import QuartzCore

/// Keeps the names on Mission Control's thumbnails on macOS 27.
///
/// There every thumbnail is a window of WindowManager, and the window server
/// tells where it is at any moment, while it moves too. (Up to macOS 26 only
/// where it will end up is known, and SpacesBarOverlay plays the same motion.)
/// So each label simply goes where its thumbnail's window is, once per frame.
///
/// Measured on macOS 27.3.1: a window's new place can be read 1–2 ms into a
/// frame, and is seen two frames later, as is what we draw in that same frame. So
/// reading a little into the frame and drawing at once puts both on screen
/// together. On a thread of its own, as the main thread is busy just then.
final class ThumbnailFollower: NSObject, @unchecked Sendable {
    struct Thumbnail: Equatable {
        let id: CGWindowID
        /// Global, origin at the top left. Its middle is exact, its edges are rounded outward.
        var frame: CGRect
        /// Being dragged: in front of the other thumbnails.
        var isLifted: Bool
    }

    /// The labels of one display. Its layers have their origin at the top left.
    final class Surface {
        let area: CGRect
        fileprivate let root: CALayer
        fileprivate let coverMask: HoleMask
        fileprivate let liftMask: HoleMask
        /// Stands in for a dragged thumbnail's label, on any display.
        fileprivate let ghost = CALayer()
        /// Until when a fullscreen Space hides the names, at the latest: Mission
        /// Control was opened from it, and it has yet to shrink into its thumbnail.
        fileprivate var coveredUntil: CFTimeInterval = 0
        fileprivate var hasZoomed = false

        init(area: CGRect, root: CALayer, names: CALayer) {
            self.area = area
            self.root = root
            coverMask = HoleMask(root, size: area.size)
            liftMask = HoleMask(names, size: area.size)
        }
    }

    struct Label {
        let layer: CALayer
        let surface: Surface
    }

    /// Called on the main thread when thumbnails came or went.
    var onChange: @MainActor () -> Void = {}

    private let lock = NSLock()
    private var surfaces: [Surface] = []
    private var thumbnails: [CGWindowID: Thumbnail] = [:]
    /// Fullscreen Spaces, which zoom in front of the Spaces bar.
    private var fronts: [CGWindowID: CGRect] = [:]
    private var labels: [CGWindowID: Label] = [:]
    private var lifted: (id: CGWindowID, frame: CGRect, movedAt: CFTimeInterval)?
    private var isClosing = false
    private var isScanning = false
    private var owner: pid_t = 0
    /// Counts runs, so a thread knows when to end.
    private var run = 0
    private let reads = DispatchQueue(label: "app.altspaces.thumbnails.read", qos: .userInteractive)
    private let scans = DispatchQueue(label: "app.altspaces.thumbnails", qos: .userInteractive)

    // MARK: From the main thread

    var isRunning: Bool { lock.withLock { !surfaces.isEmpty } }

    /// Mission Control opened. `covered`: the areas of displays that show a
    /// fullscreen Space until it has shrunk.
    @MainActor func start(_ surfaces: [Surface], covered: [CGRect]) {
        guard let owner = MissionControlTree.owner?.processIdentifier,
              let screen = NSScreen.screens.max(by: { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }) else { return }
        let now = CACurrentMediaTime()
        let (run, isNew) = lock.withLock {
            let isNew = self.surfaces.isEmpty
            self.owner = owner
            self.surfaces = surfaces
            isClosing = false
            for surface in surfaces {
                surface.hasZoomed = false
                surface.coveredUntil = covered.contains(surface.area) ? now + 0.5 : 0
            }
            if isNew { self.run += 1 }
            draw()
            return (self.run, isNew)
        }
        scan()
        guard isNew else { return }
        let link = screen.displayLink(target: self, selector: #selector(frame))
        let thread = Thread { [weak self] in
            link.add(to: .current, forMode: .common)
            while self?.lock.withLock({ self?.run == run && self?.surfaces.isEmpty == false }) == true {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.1))
            }
            link.invalidate()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Mission Control is closing: the labels follow until the thumbnails are gone.
    func close() {
        lock.withLock {
            isClosing = true
            surfaces.forEach { $0.hasZoomed = false; $0.coveredUntil = 0 }
        }
    }

    func stop() {
        lock.withLock {
            surfaces.forEach { $0.coverMask.set(nil); $0.liftMask.set(nil); $0.ghost.removeFromSuperlayer() }
            surfaces = []
            thumbnails = [:]
            fronts = [:]
            labels = [:]
            trails = [:]
            lifted = nil
        }
    }

    var current: [Thumbnail] { lock.withLock { Array(thumbnails.values) } }

    /// Which label goes with which thumbnail.
    func setLabels(_ new: [CGWindowID: Label]) {
        lock.withLock {
            guard new.count != labels.count || new.contains(where: { labels[$0.key]?.layer !== $0.value.layer }) else { return }
            labels = new
            draw()
        }
    }

    // MARK: Every frame

    @objc private func frame(_ link: CADisplayLink) {
        let length = min(max(link.targetTimestamp - link.timestamp, 0.004), 0.02)
        // The second look is for when WindowManager was late.
        for part in [0.25, 0.6] {
            let left = link.timestamp + part * length - CACurrentMediaTime()
            if left > 0 { usleep(UInt32(left * 1_000_000)) }
            if part == 0.25 { foresee() }
            guard lock.withLock({ () -> Bool in
                guard !isReading else { return false }
                isReading = true
                return true
            }) else { continue }
            reads.async { [self] in
                follow()
                lock.withLock { isReading = false }
            }
        }
        scan()
    }

    /// Where a thumbnail was in the last frames, and where it's going.
    struct Trail: Equatable {
        private var last: CGPoint
        /// How far it went in the last frame, and in the one before.
        private var step = CGVector.zero
        private var stepBefore = CGVector.zero
        /// For how many frames it has been moving.
        private var age = 0

        init(_ point: CGPoint) { last = point }

        /// `frames`: since it was last seen.
        mutating func move(to point: CGPoint, after frames: Int = 1) {
            let n = CGFloat(max(frames, 1))
            stepBefore = step
            step = CGVector(dx: (point.x - last.x) / n, dy: (point.y - last.y) / n)
            last = point
            guard hypot(step.dx, step.dy) > 0.9 else { age = 0; return }
            age += 1
            if frames > 1 { // only the average is known
                stepBefore = step
                age = max(age, 3)
            }
        }

        /// Where it probably is `frames` after it was last seen. nil if it's
        /// (nearly) at rest.
        ///
        /// All thumbnails move on springs: at first each step is about twice the
        /// one before (measured on macOS 27.3.1), later it changes as it just did.
        func foreseen(after frames: Int = 1) -> CGPoint? {
            guard age > 0, hypot(step.dx, step.dy) > 1.5 else { return nil }
            var point = last, step = step, before = stepBefore
            for i in 0..<frames {
                let pace: CGFloat
                switch age + i {
                case 1: pace = 2.1
                case 2: pace = 1.25
                default:
                    guard step.dx * before.dx + step.dy * before.dy > 0 else { return nil }
                    let ratio = hypot(step.dx, step.dy) / hypot(before.dx, before.dy)
                    // A leap: Mission Control skipped a frame. Half way back.
                    pace = ratio > 1.4 ? (1 + 1 / ratio) / 2 : min(ratio, 1)
                }
                before = step
                step = CGVector(dx: step.dx * pace, dy: step.dy * pace)
                point = CGPoint(x: point.x + step.dx, y: point.y + step.dy)
            }
            return point
        }
    }
    private var trails: [CGWindowID: Trail] = [:]
    /// Whether the window server has answered since the last frame.
    private var isRead = false
    /// Frames since it last did.
    private var framesUnread = 0
    private var isReading = false

    /// The window server at times takes 25 ms to answer, just as Mission Control
    /// sets off. So first draws what is to be expected; the answer, mostly there
    /// a millisecond later, replaces that before anyone sees it.
    private func foresee() {
        lock.withLock {
            framesUnread += 1
            if isRead {
                for (id, thumbnail) in thumbnails {
                    let seen = CGPoint(x: thumbnail.frame.midX, y: thumbnail.frame.midY)
                    if trails[id] == nil { trails[id] = Trail(seen) } else { trails[id]?.move(to: seen, after: framesUnread) }
                }
                trails = trails.filter { thumbnails[$0.key] != nil }
                isRead = false
                framesUnread = 0
            }
            guard framesUnread < 2 else { return }
            let expected = labels.compactMap { id, label -> (CALayer, CGPoint)? in
                guard thumbnails[id]?.isLifted == false, let middle = trails[id]?.foreseen(after: framesUnread + 1) else { return nil }
                return (label.layer, CGPoint(x: middle.x - label.surface.area.minX, y: middle.y - label.surface.area.minY))
            }
            guard !expected.isEmpty else { return }
            isForeseen = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (layer, position) in expected { layer.position = position }
            CATransaction.commit()
            CATransaction.flush()
        }
    }
    /// What is drawn is a guess, to be replaced even if nothing has moved.
    private var isForeseen = false

    /// Reads where the known windows are, and moves the labels there.
    private func follow() {
        let ids = lock.withLock { Array(thumbnails.keys) + Array(fronts.keys) }
        guard !ids.isEmpty else { return }
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &pointers, pointers.count, nil),
              let infos = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return }
        let found = Self.sort(infos)
        let changed = lock.withLock {
            guard !surfaces.isEmpty else { return false }
            isRead = true
            let before = thumbnails, beforeFronts = fronts
            // Others may have been found meanwhile: only touch those asked about.
            for id in ids {
                thumbnails[id] = found.thumbnails[id]
                fronts[id] = found.fronts[id]
            }
            guard isForeseen || before != thumbnails || beforeFronts != fronts || lifted != nil || surfaces.contains(where: { $0.coveredUntil > 0 }) else { return false }
            draw()
            return Set(before.keys) != Set(thumbnails.keys)
        }
        if changed { tell() }
    }

    /// Looks for new windows. Takes a few milliseconds, so not while following.
    private func scan() {
        guard lock.withLock({ () -> Bool in
            guard !isScanning, !surfaces.isEmpty else { return false }
            isScanning = true
            return true
        }) else { return }
        scans.async { [self] in
            let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            let owner = lock.withLock { self.owner }
            let found = Self.sort(all.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == owner })
            let changed = lock.withLock {
                isScanning = false
                guard !surfaces.isEmpty else { return false }
                let new = found.thumbnails.filter { thumbnails[$0.key] == nil }
                let newFronts = found.fronts.filter { fronts[$0.key] == nil }
                thumbnails.merge(new) { old, _ in old }
                fronts.merge(newFronts) { old, _ in old }
                if !newFronts.isEmpty { draw() }
                return !new.isEmpty
            }
            if changed { tell() }
        }
    }

    private func tell() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onChange() } }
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
            case desktop + 1: fronts[id] = frame // a fullscreen Space; desktops are below that
            default: break
            }
        }
        return (thumbnails, fronts)
    }

    // MARK: Drawing (with the lock held)

    private func draw() {
        isForeseen = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (id, label) in labels {
            guard let thumbnail = thumbnails[id] else { // its Space was closed
                label.layer.isHidden = true
                continue
            }
            label.layer.position = Self.middle(of: thumbnail.frame, in: label.surface.area)
            label.layer.isHidden = false
        }
        drawLifted()
        surfaces.forEach(drawCover)
        CATransaction.commit()
        CATransaction.flush()
    }

    private static func middle(of frame: CGRect, in area: CGRect) -> CGPoint {
        CGPoint(x: frame.midX - area.minX, y: frame.midY - area.minY)
    }

    /// A dragged thumbnail is in front of the others, so of their names too, and
    /// may be on another display than its own. Until it has settled again.
    private func drawLifted() {
        let now = CACurrentMediaTime()
        if let up = thumbnails.values.first(where: \.isLifted) {
            lifted = (up.id, up.frame, now)
        } else if let old = lifted {
            if let frame = thumbnails[old.id]?.frame, frame != old.frame || now - old.movedAt < 0.06 {
                lifted = (old.id, frame, frame != old.frame ? now : old.movedAt)
            } else {
                lifted = nil
            }
        }
        let label = lifted.flatMap { labels[$0.id]?.layer }
        for surface in surfaces {
            guard let lifted, let label else {
                surface.liftMask.set(nil)
                surface.ghost.removeFromSuperlayer()
                continue
            }
            let ghost = surface.ghost
            surface.liftMask.set(lifted.frame.offsetBy(dx: -surface.area.minX, dy: -surface.area.minY))
            if ghost.superlayer == nil {
                ghost.contents = label.sublayers?.first?.contents
                ghost.contentsScale = label.sublayers?.first?.contentsScale ?? 2
                ghost.bounds = label.bounds
                surface.root.addSublayer(ghost)
            }
            ghost.position = Self.middle(of: lifted.frame, in: surface.area)
            label.isHidden = true
        }
    }

    /// Our names are in front of everything, a zooming fullscreen Space included:
    /// cuts out what it covers.
    private func drawCover(_ surface: Surface) {
        let area = surface.area
        let front = fronts.values.first { area.contains(CGPoint(x: $0.midX, y: $0.midY)) }
        let thumbnail = thumbnails.values.first { area.intersects($0.frame) }?.frame.width ?? 0
        var hole: CGRect?
        if let front, front.width < area.width - 1 {
            surface.hasZoomed = true
            surface.coveredUntil = 0
            if front.width > thumbnail + 6 { hole = front }
        } else if surface.coveredUntil > CACurrentMediaTime() || (isClosing && surface.hasZoomed && front != nil) {
            hole = area // about to shrink, or done growing
        } else {
            surface.coveredUntil = 0
        }
        surface.coverMask.set(hole?.offsetBy(dx: -area.minX, dy: -area.minY))
    }

    /// A layer's mask that hides what's inside a rectangle.
    fileprivate final class HoleMask {
        private let host: CALayer
        private let size: CGSize
        private let mask = CALayer()
        private let strips = (0..<4).map { _ in CALayer() }

        init(_ host: CALayer, size: CGSize) {
            self.host = host
            self.size = size
            mask.frame = CGRect(origin: .zero, size: size)
            for strip in strips {
                strip.backgroundColor = .black
                mask.addSublayer(strip)
            }
        }

        func set(_ hole: CGRect?) {
            guard let hole else {
                if host.mask === mask { host.mask = nil }
                return
            }
            for (strip, rect) in zip(strips, Self.around(hole, in: size)) { strip.frame = rect }
            if host.mask !== mask { host.mask = mask }
        }

        /// Above, below, left and right of it.
        private static func around(_ hole: CGRect, in size: CGSize) -> [CGRect] {
            [CGRect(x: 0, y: 0, width: size.width, height: max(hole.minY, 0)),
             CGRect(x: 0, y: hole.maxY, width: size.width, height: max(size.height - hole.maxY, 0)),
             CGRect(x: 0, y: 0, width: max(hole.minX, 0), height: size.height),
             CGRect(x: hole.maxX, y: 0, width: max(size.width - hole.maxX, 0), height: size.height)]
        }
    }
}

/// Finds out which thumbnail window shows which item of a Spaces bar. Windows
/// don't say, but a window keeps its Space for as long as it exists.
enum ThumbnailPairing {
    struct Item {
        let key: Int
        /// Where the thumbnail is or will end up.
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
                let there = freeWindows.filter { abs($0.frame.midX - item.rect.midX) <= 2 && abs($0.frame.midY - item.rect.midY) <= 2 }
                if there.count == 1 { pairs[there[0].id] = item.key }
            }
        }
        return pairs
    }
}
