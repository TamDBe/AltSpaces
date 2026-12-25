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

    /// The way of a thumbnail as the bar opens, as measured.
    func testForeseesTheNextFrame() throws {
        let way: [CGFloat] = [-65, -62, -55, -46, -37, -27, -18, -10, -3, 3, 8, 12, 15.5, 18.5, 21]
        var trail = ThumbnailFollower.Trail(CGPoint(x: 0, y: way[0]))
        XCTAssertNil(trail.foreseen())
        for (now, next) in zip(way.dropFirst(), way.dropFirst(2)) {
            trail.move(to: CGPoint(x: 0, y: now))
            XCTAssertEqual(try XCTUnwrap(trail.foreseen()).y, next, accuracy: 3)
        }
    }

    func testForeseesAfterMissedFrames() throws {
        var trail = ThumbnailFollower.Trail(CGPoint(x: 0, y: 0))
        trail.move(to: CGPoint(x: 30, y: 0), after: 3) // 10 each, not one leap of 30
        XCTAssertEqual(try XCTUnwrap(trail.foreseen()).x, 40, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(trail.foreseen(after: 2)).x, 50, accuracy: 0.01)
        trail.move(to: CGPoint(x: 30, y: 0))
        XCTAssertNil(trail.foreseen(), "at rest")
    }
}
