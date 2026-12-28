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

    /// Near two items, or two windows near one: either could be it.
    func testPairsOnlyWhatFitsBothWays() {
        XCTAssertEqual(ThumbnailPairing.pair([window(10, x: 600)], with: [item(1, x: 599), item(2, x: 601)], known: [:], gone: []), [:])
        let two = [window(10, x: 599), window(11, x: 601), window(12, x: 860)]
        XCTAssertEqual(ThumbnailPairing.pair(two, with: [item(1, x: 600), item(3, x: 860)], known: [:], gone: []), [12: 3])
        // What is known already is no candidate.
        XCTAssertEqual(ThumbnailPairing.pair([window(10, x: 600), window(11, x: 860), window(12, x: 1031)],
                                             with: [item(1, x: 599), item(2, x: 601), item(3, x: 860), item(4, x: 1200)], known: [12: 1], gone: []),
                       [10: 2, 11: 3, 12: 1])
    }

    func testBarsOfDisplaysAboveEachOther() {
        let upper = CGRect(x: 0, y: -1080, width: 1920, height: 1080), lower = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let windows = [window(1, x: 500, y: -1000), window(2, x: 500, y: -60)] // the second is sliding in
        XCTAssertEqual(ThumbnailPairing.windows(windows, in: upper).map(\.id), [1])
        XCTAssertEqual(ThumbnailPairing.windows(windows, in: lower).map(\.id), [2])
    }

    /// The highlight waits for the thumbnails to slide in, or it freezes.
    func testHighlightWaitsUntilThumbnailsAreUnderWay() {
        var start = ThumbnailFollower.Start(frame: CGRect(x: 0, y: -80, width: 160, height: 90), time: 10)
        XCTAssertFalse(start.isPast(10.07), "about to set off")
        XCTAssertTrue(start.isPast(10.3), "stands still: was there already")
        start.setOffAt = 10.24
        XCTAssertFalse(start.isPast(10.26), "macOS may hold back what is drawn now")
        XCTAssertTrue(start.isPast(10.3))
    }

    /// Mission Control was opened from a fullscreen app.
    func testAFullscreenSpaceHasAllButShrunk() {
        let area = CGRect(x: 0, y: 0, width: 3008, height: 1692), thumbnail = window(10, x: 690) // its picture is 140 wide
        func hasShrunk(_ width: CGFloat, x: CGFloat = 600) -> Bool {
            ThumbnailFollower.hasShrunk(in: area, fronts: [CGRect(x: x, y: 40, width: width, height: width * 0.56)], thumbnails: [thumbnail])
        }
        XCTAssertFalse(hasShrunk(3008, x: 0))
        XCTAssertFalse(hasShrunk(700))
        XCTAssertTrue(hasShrunk(200))
        XCTAssertFalse(hasShrunk(200, x: -900), "on another display")
        XCTAssertFalse(ThumbnailFollower.hasShrunk(in: area, fronts: [CGRect(x: 0, y: 0, width: 160, height: 90)], thumbnails: []))
    }

    /// The highlight waits for that Space, but not for its last few points.
    func testAFullscreenSpaceStillShrinking() {
        let area = CGRect(x: 0, y: 0, width: 1728, height: 1117), thumbnail = window(10, x: 865) // its picture is 140 wide
        func isShrinking(_ widths: CGFloat...) -> Bool {
            ThumbnailFollower.isShrinking(in: area, fronts: widths.map { CGRect(x: 865 - $0 / 2, y: 45, width: $0, height: $0 * 0.65) }, thumbnails: [thumbnail])
        }
        XCTAssertTrue(isShrinking(900))
        XCTAssertTrue(isShrinking(1728, 190))
        XCTAssertFalse(isShrinking(1728, 142))
        XCTAssertFalse(isShrinking(1728), "the wallpaper behind")
    }
}
