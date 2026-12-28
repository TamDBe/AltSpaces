import XCTest
@testable import AltSpaces

@MainActor
final class ThumbnailNamesTests: XCTestCase {
    private typealias Layout = ThumbnailNames.Layout
    /// A 4K display: 18.8 points of it are one of the thumbnail.
    private func layout(_ screen: CGSize = CGSize(width: 3008, height: 1692)) -> Layout {
        Layout(screen: screen, text: CGSize(width: 44, height: 24), position: 5.0 / 6)
    }
    private func shows(_ window: CGRect, _ layout: Layout) -> Bool {
        !Layout.pieces(of: window, without: layout.strips).isEmpty
    }

    func testIsOneWindowAtWholePointsOfTheThumbnail() {
        for screen in [CGSize(width: 3008, height: 1692), CGSize(width: 1728, height: 1117)] {
            let it = layout(screen)
            XCTAssertEqual(it.strips.count, 1)
            XCTAssertEqual(it.band, it.band.integral)
            XCTAssertEqual(it.strips[0].minY, (it.band.minY * it.unit).rounded(.up))
            XCTAssertEqual(it.strips[0].midX, screen.width / 2, accuracy: it.unit)
        }
    }

    func testSmallWindowsStayVisible() {
        let name = layout().strips[0]
        let small = CGRect(x: name.midX - 60, y: name.midY - 20, width: 120, height: 40)
        XCTAssertFalse(shows(small, layout()))
        var it = layout()
        it.cut(for: [small])
        XCTAssertEqual(it.strips.count, 2)
        XCTAssertTrue(shows(small, it))
        XCTAssertEqual(it.strips[1].minY - it.strips[0].maxY, 1)
        // One gap is enough for windows beside each other, not for one below.
        let beside = small.offsetBy(dx: 150, dy: 5), below = CGRect(x: small.minX, y: name.maxY - 60, width: 90, height: 50)
        it.cut(for: [small, beside, below])
        XCTAssertEqual(it.strips.count, 3)
        for window in [small, beside, below] { XCTAssertTrue(shows(window, it)) }
    }

    func testOnlyCutsForWindowsThatWouldBeSeen() {
        let name = layout().strips[0]
        let small = CGRect(x: name.midX - 60, y: name.midY - 20, width: 120, height: 40)
        var it = layout()
        it.cut(for: [CGRect(x: 0, y: 0, width: 3008, height: 1692), small]) // behind another
        XCTAssertEqual(it.strips.count, 1)
        it.cut(for: [name.insetBy(dx: -30, dy: 0)]) // sticks out
        XCTAssertEqual(it.strips.count, 1)
        // Only what sticks out from behind another window is under the name.
        let front = CGRect(x: 0, y: 0, width: 3008, height: name.midY), back = CGRect(x: name.minX + 9, y: 500, width: 200, height: name.midY + 60 - 500)
        it.cut(for: [front, back])
        XCTAssertEqual(it.strips.count, 2)
        XCTAssertFalse(Layout.pieces(of: back, without: [front] + it.strips).isEmpty)
    }

    func testPartsCoverTheWholeName() {
        var it = layout()
        let name = it.strips[0]
        it.cut(for: stride(from: name.minY + 5, to: name.maxY - 45, by: 60).map { CGRect(x: name.minX + 5, y: $0, width: 50, height: 40) })
        XCTAssertGreaterThan(it.strips.count, 3)
        XCTAssertEqual(it.parts.first?.lowerBound, 0)
        XCTAssertEqual(it.parts.last?.upperBound, Int(it.band.height))
        for (a, b) in zip(it.parts, it.parts.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
    }

    func testNewWindowsAreLookedAtAgainOnce() {
        var settling = ThumbnailNames.Settling()
        XCTAssertTrue(settling.begin([1, 2], on: 5))
        XCTAssertFalse(settling.begin([1, 2], on: 5), "is due already")
        XCTAssertTrue(settling.begin([3], on: 6), "each Space has its own")
        // Others take their place.
        XCTAssertTrue(settling.begin([4], on: 5))
        XCTAssertFalse(settling.isDue([1, 2], on: 5))
        settling.end([1, 2], on: 5)
        XCTAssertTrue(settling.isDue([4], on: 5), "the first ones' end is not theirs")
        settling.end([4], on: 5)
        XCTAssertFalse(settling.isDue([4], on: 5))
        XCTAssertTrue(settling.begin([4], on: 5), "later they are looked at anew")
        XCTAssertTrue(settling.isDue([3], on: 6))
    }

    /// Windows are listed anew as names are turned on, and not at all while they are off.
    func testLooksAtWindowsOnlyWhileNamesAreOn() async throws {
        try XCTSkipUnless(MissionControlTree.isInWindowManager, "macOS 27 only")
        var isOn = false, lists = 0
        let names = ThumbnailNames()
        names.isOn = { isOn }
        names.listWindows = { lists += 1; return [] }
        func check() async {
            names.checkSoon()
            try? await Task.sleep(for: .seconds(0.5))
        }
        names.start()
        await check()
        XCTAssertEqual(lists, 0)
        isOn = true
        names.update()
        XCTAssertEqual(lists, 1, "before any name is cut")
        names.update()
        XCTAssertEqual(lists, 1)
        await check()
        XCTAssertEqual(lists, 2)
        isOn = false
        names.update()
        await check()
        XCTAssertEqual(lists, 2)
        isOn = true
        names.update()
        XCTAssertEqual(lists, 3, "may have changed meanwhile")
    }
}
