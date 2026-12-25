import XCTest
@testable import AltSpaces

final class ThumbnailFollowerTests: XCTestCase {
    private func window(_ id: CGWindowID, x: CGFloat, y: CGFloat = 95.5) -> ThumbnailFollower.Thumbnail {
        .init(id: id, frame: CGRect(x: x - 85, y: y - 65, width: 170, height: 130), isLifted: false)
    }
    private func item(_ key: Int, x: CGFloat) -> ThumbnailPairing.Item {
        .init(key: key, rect: CGRect(x: x - 69.5, y: 46, width: 139, height: 90))
    }

    /// As measured, in points from the thumbnail's corner.
    func testThePictureWithinAThumbnail() {
        XCTAssertEqual(MissionControlTree.picture(in: CGRect(x: 1121, y: 13, width: 190, height: 129)),
                       CGRect(x: 1136, y: 28, width: 160, height: 90))
        // It has its display's shape: 1728x1117.
        let small = MissionControlTree.picture(in: CGRect(x: 0, y: 0, width: 169.23, height: 129))
        XCTAssertEqual(small.width / small.height, 1728.0 / 1117, accuracy: 0.001)
        // Nothing left to cut a margin off.
        XCTAssertEqual(MissionControlTree.picture(in: CGRect(x: 0, y: 0, width: 20, height: 20)).size, CGSize(width: 20, height: 20))
    }

    func testLabelWindowsCoverNoMoreThanTheName() {
        let screen = CGRect(x: -1728, y: 324, width: 1728, height: 1200)
        func frame(_ position: CGFloat, size: CGFloat = 0.2, isBand: Bool = true) -> CGRect {
            MissionControlTree.floatingLabelFrame(screen, size: size, position: position, isBand: isBand)
        }
        XCTAssertEqual(frame(0.5), CGRect(x: -1728, y: 744, width: 1728, height: 360))
        XCTAssertEqual(frame(1.0 / 6).maxY, screen.maxY - 20)
        XCTAssertEqual(frame(5.0 / 6).minY, screen.minY + 20)
        // The largest stays on its display.
        XCTAssertEqual(frame(1.0 / 6, size: 0.5).maxY, screen.maxY)
        XCTAssertEqual(frame(5.0 / 6, size: 0.5).minY, screen.minY)
        // Up to macOS 26 it is as large as the display.
        XCTAssertEqual(frame(0.5, isBand: false), screen)
    }

    func testPairsByOrderWhileTheBarOpens() {
        // On their way: nowhere near their places yet.
        let windows = [window(12, x: 780, y: -40), window(10, x: 600, y: -40), window(11, x: 690, y: -40)]
        let area = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let pairs = ThumbnailPairing.pair(ThumbnailPairing.windows(windows, in: area),
                                          with: [item(1, x: 518), item(2, x: 689), item(3, x: 860)], known: [:], gone: [])
        XCTAssertEqual(pairs, [10: 1, 11: 2, 12: 3])
    }

    func testKnownPairsStayAndANewDesktopGetsTheNewWindow() {
        // Dragged past its neighbor, a window keeps its Space.
        let known: [CGWindowID: Int] = [10: 1, 11: 2]
        let windows = [window(11, x: 400), window(10, x: 600), window(12, x: 860)]
        XCTAssertEqual(ThumbnailPairing.pair(windows, with: [item(1, x: 518), item(2, x: 689), item(3, x: 860)], known: known, gone: []),
                       [10: 1, 11: 2, 12: 3])
    }

    func testWaitsRatherThanGuess() {
        // Two windows but one item so far: only the one in its place is certain.
        let windows = [window(12, x: 860), window(13, x: 1031)]
        XCTAssertEqual(ThumbnailPairing.pair(windows, with: [item(3, x: 860)], known: [:], gone: []), [12: 3])
        XCTAssertEqual(ThumbnailPairing.pair(windows, with: [item(3, x: 700)], known: [:], gone: []), [:])
        // A closed desktop's item, still listed, doesn't get a new one's window.
        XCTAssertEqual(ThumbnailPairing.pair([window(14, x: 860)], with: [item(3, x: 860)], known: [:], gone: [3]), [:])
    }

    func testBarsOfDisplaysAboveEachOther() {
        let upper = CGRect(x: 0, y: -1080, width: 1920, height: 1080), lower = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let windows = [window(1, x: 500, y: -1000), window(2, x: 500, y: -60)] // the second is sliding in
        XCTAssertEqual(ThumbnailPairing.windows(windows, in: upper).map(\.id), [1])
        XCTAssertEqual(ThumbnailPairing.windows(windows, in: lower).map(\.id), [2])
    }

    func testAPickedSpaceCoversTheBarOnceItHasGrown() {
        var zoom = ThumbnailFollower.Zoom()
        func after(_ widths: [CGFloat]) -> Bool {
            widths.forEach { zoom.move(to: $0, of: 3008) }
            return zoom.isGrown
        }
        XCTAssertFalse(after([3008, 3008]), "Mission Control is just open")
        XCTAssertFalse(after([160, 199, 1766, 3006]))
        XCTAssertTrue(after([3008, 3008]))
        // Opened from a fullscreen app, which shrinks into its thumbnail; then
        // the desktop behind it is all there is.
        zoom = .init()
        XCTAssertFalse(after([3008, 2900, 1200, 160, 160, 3008]))
    }

    /// A thumbnail's spring as measured on macOS 27.3.1, read once per frame:
    /// when its name may show, and how far it still has to go then.
    private func way(from: CGFloat, to: CGFloat, missing: Set<Int> = []) -> (shownAt: TimeInterval?, left: CGFloat) {
        var rest = ThumbnailFollower.Stillness()
        for i in 0..<30 { rest.see(CGPoint(x: from, y: 0), at: Double(i - 30) / 60) }
        XCTAssertTrue(rest.isStill(target: nil))
        var hasLeft = false
        for i in 1..<60 where !missing.contains(i) {
            let t = Double(i) / 60, u = 2 * .pi / 0.37 * t
            let x = to + (from - to) * (1 + u) * exp(-u)
            rest.see(CGPoint(x: x.rounded(), y: 0), at: t)
            let isStill = rest.isStill(target: CGPoint(x: to, y: 0))
            if !isStill { hasLeft = true }
            if hasLeft, isStill { return (t, abs(x - to)) }
        }
        return (nil, 0)
    }

    func testANameShowsOnlyOnceItsThumbnailHasArrived() throws {
        for (from, to) in [(CGFloat(1600), CGFloat(1504)), (0, 110), (0, 14)] {
            let (time, left) = way(from: from, to: to)
            XCTAssertLessThanOrEqual(left, 2)
            XCTAssertLessThan(try XCTUnwrap(time), 0.5)
        }
        // Mission Control skips frames now and then.
        XCTAssertLessThan(way(from: 1600, to: 1504, missing: [2, 3, 6, 7, 8]).left, 2)
    }

    func testANameGoesWithItsThumbnailsFirstStep() {
        var rest = ThumbnailFollower.Stillness()
        for i in 0...12 { rest.see(CGPoint(x: 1600, y: 73), at: Double(i) / 60) }
        XCTAssertTrue(rest.isStill(target: nil))
        rest.see(CGPoint(x: 1597, y: 73), at: 1.15) // not looked at in between
        XCTAssertFalse(rest.isStill(target: CGPoint(x: 1600, y: 73), isShown: true))
    }

    /// The last points of the way: once there, a name doesn't come and go.
    func testANameStaysAsItsThumbnailSettles() {
        var rest = ThumbnailFollower.Stillness()
        let place = CGPoint(x: 1600, y: 73)
        for (i, off) in [CGFloat(3), 2, 1, 1, 1].enumerated() { rest.see(CGPoint(x: 1600 - off, y: 73 - off), at: Double(i) / 60) }
        XCTAssertTrue(rest.isStill(target: place))
        rest.see(place, at: 5.0 / 60)
        XCTAssertTrue(rest.isStill(target: place, isShown: true))
    }

    func testALateAnswerDoesNotMeanItStands() {
        var rest = ThumbnailFollower.Stillness()
        let place = CGPoint(x: 1600, y: 73)
        rest.see(CGPoint(x: 1590, y: 60), at: 0)
        rest.see(CGPoint(x: 1598, y: 71), at: 0.016)
        XCTAssertFalse(rest.isStill(target: place))
        rest.see(CGPoint(x: 1600, y: 73), at: 0.2)
        XCTAssertFalse(rest.isStill(target: place), "it came just now, for all we know")
        rest.see(CGPoint(x: 1600, y: 73), at: 0.26)
        XCTAssertTrue(rest.isStill(target: place))
    }

    func testAThumbnailAwayFromItsPlaceIsGivenLonger() {
        var rest = ThumbnailFollower.Stillness()
        let start = CGPoint(x: 1500, y: -37), place = CGPoint(x: 1600, y: 73)
        for i in 0...6 { rest.see(start, at: Double(i) / 60) }
        XCTAssertFalse(rest.isStill(target: place), "about to set off")
        XCTAssertFalse(ThumbnailFollower.Stillness().isStill(target: nil), "never seen")
        for i in 7...12 { rest.see(start, at: Double(i) / 60) }
        XCTAssertTrue(rest.isStill(target: place), "that place was wrong")
    }
}
