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
        /// Where it shows its Space: the name's place.
        var picture: CGRect { MissionControlTree.picture(in: frame) }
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
        fileprivate var zoom = Zoom()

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

    /// Keeps time with one display. They all draw their frames at different
    /// moments, and WindowManager moves each one's thumbnails in step with it.
    private final class Beat: NSObject {
        let area: CGRect
        let onFrame: (Beat, CADisplayLink) -> Void
        var trails: [CGWindowID: Trail] = [:]
        /// Whether the window server has answered since the last frame.
        var isRead = false
        /// Frames since it last did.
        var framesUnread = 0
        var isReading = false
        /// When its windows were last read in full.
        var describedAt: CFTimeInterval = 0

        init(area: CGRect, onFrame: @escaping (Beat, CADisplayLink) -> Void) {
            self.area = area
            self.onFrame = onFrame
        }
        @objc func frame(_ link: CADisplayLink) { onFrame(self, link) }
    }
    private var beats: [Beat] = []

    /// Called on the main thread when thumbnails came or went.
    var onChange: @MainActor () -> Void = {}

    private let lock = NSLock()
    private var surfaces: [Surface] = []
    private var thumbnails: [CGWindowID: Thumbnail] = [:]
    /// The Spaces shown below the bar, by their wallpaper or, if fullscreen, a
    /// window like it. A picked one grows out of its thumbnail in front of the bar.
    private var fronts: [CGWindowID: CGRect] = [:]
    private var labels: [CGWindowID: Label] = [:]
    private var lifted: (id: CGWindowID, frame: CGRect, movedAt: CFTimeInterval)?
    private var isClosing = false
    private var isScanning = false
    /// When new windows were last looked for.
    private var scannedAt: CFTimeInterval = 0
    /// When something last moved.
    private var movedAt: CFTimeInterval = 0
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
        guard let owner = MissionControlTree.owner?.processIdentifier else { return }
        let now = CACurrentMediaTime()
        let (run, isNew) = lock.withLock {
            let isNew = self.surfaces.isEmpty
            self.owner = owner
            self.surfaces = surfaces
            isClosing = false
            movedAt = now
            awakeUntil = now + 0.5
            for surface in surfaces {
                surface.hasZoomed = false
                surface.zoom = Zoom()
                surface.coveredUntil = covered.contains(surface.area) ? now + 0.5 : 0
            }
            if isNew { self.run += 1 }
            draw()
            return (self.run, isNew)
        }
        isHidden = false
        scan()
        guard isNew else { return }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for surface in surfaces {
            guard let screen = NSScreen.screens.first(where: {
                $0.frame.minX == surface.area.minX && top - $0.frame.maxY == surface.area.minY
            }) else { continue }
            let beat = Beat(area: surface.area) { [weak self] in self?.frame($0, $1) }
            lock.withLock { beats.append(beat) }
            let link = screen.displayLink(target: beat, selector: #selector(Beat.frame))
            // One each: a beat waits for the right moment within its frame.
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
            beats = []
            lifted = nil
        }
    }

    /// Hides all names at once, whatever the thumbnails do.
    var isHidden = false {
        didSet {
            lock.withLock {
                isUnseen = isHidden
                if !isHidden { awakeUntil = max(awakeUntil, CACurrentMediaTime() + 0.5) }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                surfaces.forEach { $0.root.isHidden = isHidden }
                CATransaction.commit()
                CATransaction.flush()
            }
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

    private func frame(_ beat: Beat, _ link: CADisplayLink) {
        let length = min(max(link.targetTimestamp - link.timestamp, 0.004), 0.02)
        func wait(until part: Double) {
            let left = link.timestamp + part * length - CACurrentMediaTime()
            if left > 0 { usleep(UInt32(left * 1_000_000)) }
        }
        // With the names hidden, all there is to know is when the thumbnails are gone.
        let (isUnseen, isDue) = lock.withLock { () -> (Bool, Bool) in
            let now = CACurrentMediaTime(), isDue = self.isUnseen && now - lookedAt > 0.05
            if isDue { lookedAt = now }
            return (self.isUnseen, isDue)
        }
        if isUnseen {
            guard isDue else { return }
            reads.async { [self] in follow(for: nil) }
            scan()
            return
        }
        if isResting() {
            wait(until: 0.25)
            guard hasMoved(beat) else { return }
            lock.withLock { movedAt = CACurrentMediaTime() }
        }
        // The second look is for when WindowManager was late. (At 120 Hz the next
        // frame does that.)
        for part in length < 0.012 ? [0.25] : [0.25, 0.6] {
            wait(until: part)
            if part == 0.25 { foresee(beat) }
            guard lock.withLock({ () -> Bool in
                guard !beat.isReading else { return false }
                beat.isReading = true
                return true
            }) else { continue }
            reads.async { [self] in
                follow(for: beat)
                lock.withLock { beat.isReading = false }
            }
        }
        scan()
    }

    // MARK: At rest

    /// Mostly nothing moves while Mission Control is open.
    private func isResting() -> Bool {
        lock.withLock {
            let now = CACurrentMediaTime()
            return now > awakeUntil && now - movedAt > 0.1 && lifted == nil && !isClosing
                && surfaces.allSatisfy { $0.coveredUntil == 0 }
        }
    }

    /// Asks for one thumbnail only: they set off together. What else there might
    /// be is looked for now and then.
    private func hasMoved(_ beat: Beat) -> Bool {
        let (known, isDue) = lock.withLock { () -> (Thumbnail?, Bool) in
            let now = CACurrentMediaTime(), isDue = now - lookedAt > 0.2
            if isDue { lookedAt = now }
            return (thumbnails.values.first { beat.area.intersects($0.frame) }, isDue)
        }
        if isDue {
            reads.async { [self] in follow(for: nil) }
            scan()
        }
        guard let known else { return false }
        return SkyLight.frame(ofWindow: known.id) != known.frame
    }
    private var lookedAt: CFTimeInterval = 0
    private var awakeUntil: CFTimeInterval = 0
    /// `isHidden`, for the other threads.
    private var isUnseen = false

    /// Something is about to move, or to appear: looks closely for a while.
    func wake(for duration: CFTimeInterval = 0.5) {
        lock.withLock { awakeUntil = max(awakeUntil, CACurrentMediaTime() + duration) }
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

    /// The window server at times takes 25 ms to answer, just as Mission Control
    /// sets off. So first draws what is to be expected; the answer, mostly there
    /// a millisecond later, replaces that before anyone sees it.
    private func foresee(_ beat: Beat) {
        lock.withLock {
            beat.framesUnread += 1
            let own = labels.filter { $0.value.surface.area == beat.area }
            if beat.isRead {
                for id in own.keys {
                    guard let picture = thumbnails[id]?.picture else { continue }
                    let seen = CGPoint(x: picture.midX, y: picture.midY)
                    if beat.trails[id] == nil { beat.trails[id] = Trail(seen) } else { beat.trails[id]?.move(to: seen, after: beat.framesUnread) }
                }
                beat.trails = beat.trails.filter { thumbnails[$0.key] != nil }
                beat.isRead = false
                beat.framesUnread = 0
            }
            guard beat.framesUnread < 2 else { return }
            let expected = own.compactMap { id, label -> (CALayer, CGPoint)? in
                guard thumbnails[id]?.isLifted == false, let middle = beat.trails[id]?.foreseen(after: beat.framesUnread + 1) else { return nil }
                return (label.layer, CGPoint(x: middle.x - beat.area.minX, y: middle.y - beat.area.minY))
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
    /// `beat`: only on its display. The others' are read in step with theirs.
    private func follow(for beat: Beat?) {
        let ids = lock.withLock { () -> [CGWindowID] in
            guard let beat, lifted == nil, beats.count > 1 else { return Array(thumbnails.keys) + Array(fronts.keys) }
            func isElsewhere(_ frame: CGRect) -> Bool {
                !beat.area.intersects(frame) && beats.contains { $0.area.intersects(frame) }
            }
            return thumbnails.values.filter { !isElsewhere($0.frame) }.map(\.id) + fronts.filter { !isElsewhere($0.value) }.map(\.key)
        }
        guard !ids.isEmpty else { return }
        let found = positions(of: ids, for: beat) ?? Self.sort(Self.describe(ids))
        let changed = lock.withLock {
            guard !surfaces.isEmpty else { return false }
            if let beat { beat.isRead = true } else { beats.forEach { $0.isRead = true } }
            let before = thumbnails, beforeFronts = fronts
            // Others may have been found meanwhile: only touch those asked about.
            for id in ids {
                thumbnails[id] = found.thumbnails[id]
                fronts[id] = found.fronts[id]
            }
            if before != thumbnails || beforeFronts != fronts { movedAt = CACurrentMediaTime() }
            guard isForeseen || before != thumbnails || beforeFronts != fronts || lifted != nil || surfaces.contains(where: { $0.coveredUntil > 0 }) else { return false }
            draw()
            return Set(before.keys) != Set(thumbnails.keys)
        }
        if changed { tell() }
    }

    /// Only where they are, which is a lot less work than all about them. Nil if
    /// more is needed: one is gone, or may be lifted, and every so often.
    private func positions(of ids: [CGWindowID], for beat: Beat?) -> (thumbnails: [CGWindowID: Thumbnail], fronts: [CGWindowID: CGRect])? {
        guard let beat, !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return nil }
        let known = lock.withLock { () -> (thumbnails: [CGWindowID: Thumbnail], fronts: [CGWindowID: CGRect])? in
            let now = CACurrentMediaTime()
            guard lifted == nil, now - beat.describedAt < 0.05 else { beat.describedAt = now; return nil }
            return (thumbnails, fronts)
        }
        guard var known else { return nil }
        for id in ids {
            guard let frame = SkyLight.frame(ofWindow: id) else { return nil }
            if let old = known.thumbnails[id] {
                known.thumbnails[id] = Thumbnail(id: id, frame: frame, isLifted: old.isLifted)
            } else if known.fronts[id] != nil {
                known.fronts[id] = frame
            }
        }
        return known
    }

    /// Looks for new windows. (macOS only announces some of them.)
    private func scan() {
        guard lock.withLock({ () -> Bool in
            // Once per frame of the slower display will do, and less if nothing moves.
            let now = CACurrentMediaTime()
            guard !isScanning, !surfaces.isEmpty, now - scannedAt > (now - movedAt < 0.1 ? 0.012 : 0.03) else { return false }
            isScanning = true
            scannedAt = now
            return true
        }) else { return }
        scans.async { [self] in
            // The ids alone take a fraction of the time. Only new ones are looked
            // into, and all of them now and then, should one have changed its level.
            let (owner, known) = lock.withLock { () -> (pid_t, Set<CGWindowID>) in
                if scannedAt - forgotAt > 0.25 { passedOver = []; forgotAt = scannedAt }
                return (self.owner, passedOver.union(thumbnails.keys).union(fronts.keys))
            }
            let new = Self.windowsOnScreen().filter { !known.contains($0) }
            let infos = Self.describe(new)
            let found = Self.sort(infos.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == owner })
            let changed = lock.withLock {
                isScanning = false
                passedOver.formUnion(new.filter { found.thumbnails[$0] == nil && found.fronts[$0] == nil })
                guard !surfaces.isEmpty else { return false }
                let new = found.thumbnails.filter { thumbnails[$0.key] == nil }
                let newFronts = found.fronts.filter { fronts[$0.key] == nil }
                thumbnails.merge(new) { old, _ in old }
                fronts.merge(newFronts) { old, _ in old }
                if !new.isEmpty || !newFronts.isEmpty { movedAt = CACurrentMediaTime() }
                if !newFronts.isEmpty { draw() }
                return !new.isEmpty
            }
            if changed { tell() }
        }
    }

    /// Windows on screen that turned out to be something else, and when they
    /// were last forgotten.
    private var passedOver: Set<CGWindowID> = []
    private var forgotAt: CFTimeInterval = 0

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
            case ...(desktop + 1): fronts[id] = frame // a fullscreen Space's; desktops' are below that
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
            label.layer.position = Self.middle(of: thumbnail.picture, in: label.surface.area)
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
            surface.liftMask.set(MissionControlTree.picture(in: lifted.frame).offsetBy(dx: -surface.area.minX, dy: -surface.area.minY))
            if ghost.superlayer == nil {
                ghost.contents = label.sublayers?.first?.contents
                ghost.contentsScale = label.sublayers?.first?.contentsScale ?? 2
                ghost.bounds = label.bounds
                surface.root.addSublayer(ghost)
            }
            ghost.position = Self.middle(of: MissionControlTree.picture(in: lifted.frame), in: surface.area)
            label.isHidden = true
        }
    }

    /// Our names are in front of everything, a zooming fullscreen Space included:
    /// cuts out what it covers.
    private func drawCover(_ surface: Surface) {
        let area = surface.area
        // Only one that's on its way is smaller than the display.
        let front = fronts.values.filter { area.contains(CGPoint(x: $0.midX, y: $0.midY)) }.min { $0.width < $1.width }
        let thumbnail = thumbnails.values.first { area.intersects($0.frame) }?.picture.width ?? 0
        var hole: CGRect?
        surface.zoom.move(to: front?.width ?? 0, of: area.width)
        if let front, front.width < area.width - 1 {
            surface.hasZoomed = true
            surface.coveredUntil = 0
            if front.width > thumbnail + 1 { hole = front }
        } else if surface.zoom.isGrown || surface.coveredUntil > CACurrentMediaTime() || (isClosing && surface.hasZoomed && front != nil) {
            hole = area // done growing, or about to shrink
        } else {
            surface.coveredUntil = 0
        }
        surface.coverMask.set(hole?.offsetBy(dx: -area.minX, dy: -area.minY))
    }

    /// Whether a Space has grown to fill its display: it then stays in front of the
    /// bar for the moment until Mission Control is gone.
    struct Zoom {
        private var width: CGFloat = 0
        private var isGrowing = false
        private(set) var isGrown = false

        mutating func move(to new: CGFloat, of full: CGFloat) {
            guard new > 0 else { return }
            if new < full - 1 {
                isGrowing = new > width || (new == width && isGrowing)
                isGrown = false
            } else if width < full - 1, isGrowing {
                isGrown = true
            }
            width = new
        }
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
