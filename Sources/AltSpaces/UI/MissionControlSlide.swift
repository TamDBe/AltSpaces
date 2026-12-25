import AppKit

/// Makes the name labels on the desktops swipe along in Mission Control.
///
/// Outside Mission Control the window server slides a Space with everything on
/// it. In Mission Control the Dock moves only the wallpapers (one window per
/// Space) and leaves our label windows where they are. So while it is open, each
/// label's text follows its Space's wallpaper; the label window itself stays
/// put, which keeps the text from showing on a neighbouring display.
///
/// Picking a Space is different: there the Dock zooms that Space's windows in
/// together, our labels included, so the text must stay where it is in its window.
@MainActor
final class MissionControlSlide {
    /// A label: its Space, the view that draws it, and its display.
    struct Label {
        let space: SkyLight.SpaceID
        let view: NSView
        let screen: NSScreen
    }
    var labels: () -> [Label] = { [] }
    /// True for a moment while thumbnails are about to move: nothing swipes then,
    /// and asking the window server could hold up their labels.
    var isPaused: () -> Bool = { false }

    private var link: CADisplayLink?
    private var wallpapers: [SkyLight.SpaceID: CGWindowID] = [:]
    private var searched: CFTimeInterval = 0
    /// `step`: how far it last went in one of the Dock's frames; `stepBefore`: in the one before.
    private struct Motion { var x: CGFloat; var time: CFTimeInterval; var step: CGFloat; var stepBefore: CGFloat; var shown: CGFloat }
    private var motions: [SkyLight.SpaceID: Motion] = [:]

    func start() {
        guard link == nil else { return }
        // On macOS 27 there are none unless they are behind app windows.
        guard !MissionControlTree.isInWindowManager || !labels().isEmpty else { return }
        motions = [:]
        findWallpapers()
        // In step with the screen: a plain timer drifts against it, so the
        // labels would lag now more, now less.
        let screen = NSScreen.screens.max { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }
        link = screen?.displayLink(target: self, selector: #selector(frame))
        link?.add(to: .main, forMode: .common)
        follow()
    }

    @objc private func frame(_ link: CADisplayLink) {
        // On macOS 27 every look is a request to a busy window server: while
        // nothing moves, half of them will do.
        if MissionControlTree.isInWindowManager, motions.values.allSatisfy({ $0.step == 0 }) {
            skips.toggle()
            if skips { return }
        }
        follow()
    }
    private var skips = false

    func stop() {
        link?.invalidate()
        link = nil
        for label in labels() { place(label.view, 0) }
    }

    /// The Dock's (macOS 27: WindowManager's) windows below the desktop level that belong to one Space.
    private func findWallpapers() {
        searched = CACurrentMediaTime()
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        var found: [SkyLight.SpaceID: CGWindowID] = [:]
        for info in CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard let owner = info[kCGWindowOwnerName as String] as? String, MissionControlTree.wallpaperOwners.contains(owner),
                  let layer = info[kCGWindowLayer as String] as? Int, layer < desktop,
                  let number = info[kCGWindowNumber as String] as? CGWindowID else { continue }
            let spaces = SkyLight.spaces(forWindows: [number])
            if spaces.count == 1 { found[spaces[0]] = number }
        }
        wallpapers = found
    }

    private func follow() {
        guard !isPaused() else { return }
        let labels = self.labels()
        let now = CACurrentMediaTime()
        // Spaces can be added while Mission Control is open.
        if now - searched > (MissionControlTree.isInWindowManager ? 2 : 0.5), labels.contains(where: { wallpapers[$0.space] == nil }) { findWallpapers() }
        let wanted = Set(labels.compactMap { wallpapers[$0.space] })
        guard !wanted.isEmpty else { return }
        var ids = wanted.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &ids, ids.count, nil),
              let infos = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return }
        var frames: [CGWindowID: CGRect] = [:] // of the wallpapers on screen
        for info in infos where info[kCGWindowIsOnscreen as String] as? Bool == true {
            guard let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String],
                  let rect = CGRect(dictionaryRepresentation: bounds as! CFDictionary) else { continue }
            frames[number] = rect
        }
        var offsets: [SkyLight.SpaceID: CGFloat] = [:]
        for label in labels {
            guard let wallpaper = wallpapers[label.space] else { continue }
            let offset: CGFloat
            if let known = offsets[label.space] {
                offset = known
            } else if let frame = frames[wallpaper], frame.width < label.screen.frame.width - 0.5 {
                motions[label.space] = nil
                offset = 0 // zooming in, and our label window with it
            } else if let frame = frames[wallpaper] {
                offset = predict(label.space, frame.minX - label.screen.frame.minX, now)
            } else {
                motions[label.space] = nil
                offset = label.screen.frame.width * 2 // not showing: ready to come in
            }
            offsets[label.space] = offset
            place(label.view, offset)
        }
    }

    /// What we draw now shows about a frame after the wallpaper's position was
    /// read; at swipe speed that is a visible gap, so look one of the Dock's
    /// frames ahead.
    ///
    /// Let go of, the Space glides in with each step a little shorter than the
    /// last: so will the next one be. Under the fingers steps are uneven, so there
    /// it takes their average.
    private func predict(_ space: SkyLight.SpaceID, _ x: CGFloat, _ now: CFTimeInterval) -> CGFloat {
        guard var motion = motions[space] else {
            motions[space] = Motion(x: x, time: now, step: 0, stepBefore: 0, shown: x)
            return x
        }
        if x != motion.x {
            // The Dock moves them 60 times a second, and may skip a frame.
            let frames = max(1, ((now - motion.time) * 60 + 0.35).rounded(.down))
            motion.stepBefore = motion.step
            motion.step = (x - motion.x) / frames
            motion.x = x
            motion.time = now
        } else if now - motion.time > 0.04 {
            motion.step = 0 // standing still
            motion.stepBefore = 0
        }
        var next = x
        if motion.step != 0 {
            let ratio = motion.stepBefore == 0 ? 1 : motion.step / motion.stepBefore
            next += (0.6...1.15).contains(ratio) ? motion.step * ratio
                : ratio > 0 ? (motion.step + motion.stepBefore) / 2 : motion.step
            if x != 0, (next < 0) != (x < 0) { next = 0 } // never past its resting place
            // A hair ahead of that already: wait, rather than shake.
            let back = (motion.shown - next) * motion.step
            if back > 0, abs(motion.shown - next) < 1.5 { next = motion.shown }
        }
        motion.shown = next
        motions[space] = motion
        return next
    }

    private func place(_ view: NSView, _ x: CGFloat) {
        if view.frame.minX != x { view.setFrameOrigin(CGPoint(x: x, y: view.frame.minY)) }
    }
}
