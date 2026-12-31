import XCTest
@testable import AltSpaces

final class DisplayLayoutTests: XCTestCase {
    private let builtIn = DisplayLayout.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), scale: 2)
    private let external = DisplayLayout.Display(id: 2, frame: CGRect(x: 1728, y: 0, width: 2560, height: 1440), scale: 1)

    /// HDR video comes and goes: macOS reports a change many times, with the displays as they were.
    func testBrightnessStepsAreNoChange() {
        var layout = DisplayLayout([builtIn, external])
        for step in 0..<25 {
            XCTAssertFalse(layout.isChanging(to: [builtIn, external], at: 100 + Double(step) * 0.08))
        }
    }

    func testDisplaysThatComeGoOrMove() {
        let moved = DisplayLayout.Display(id: 2, frame: external.frame.offsetBy(dx: -4288, dy: 0), scale: 1)
        let resized = DisplayLayout.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1496, height: 967), scale: 2)
        let sharper = DisplayLayout.Display(id: 2, frame: external.frame, scale: 2)
        for displays in [[builtIn], [builtIn, moved], [resized, external], [builtIn, sharper], []] {
            var layout = DisplayLayout([builtIn, external])
            XCTAssertTrue(layout.isChanging(to: displays, at: 100))
        }
    }

    /// macOS reports one change several times while it settles.
    func testAChangeLastsAMoment() {
        var layout = DisplayLayout([builtIn])
        XCTAssertTrue(layout.isChanging(to: [builtIn, external], at: 100))
        XCTAssertTrue(layout.isChanging(to: [builtIn, external], at: 101.5))
        XCTAssertFalse(layout.isChanging(to: [builtIn, external], at: 103))
        XCTAssertTrue(layout.isChanging(to: [builtIn], at: 200))
    }
}
