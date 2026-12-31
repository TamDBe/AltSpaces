import AppKit
import XCTest
@testable import AltSpaces

/// The shortcut's sessions, without Mission Control: as on macOS 27, except where it says so.
@MainActor
final class ShortcutTests: XCTestCase {
    /// A Spaces bar with five Spaces, the first of them current.
    private final class Bar: ShortcutBar {
        var isOpen = false
        var isClosing = false
        var vanishedAt: CFTimeInterval = 0
        var isExpanded = false
        var highlight: Int?
        var chosen: [Int] = []
        var toggled = 0
        var isGone: Bool { !isOpen }
        var knowsCurrent: Bool { isOpen && isExpanded }
        var hasHighlight: Bool { highlight != nil }
        /// Goes on with what waits for Mission Control to be gone.
        var gone: (() -> Void)?
        var didClose: () -> Void = {}

        func open(expanded: Bool) { (isOpen, isExpanded) = (true, expanded) }
        func close() {
            (isOpen, isExpanded, isClosing, highlight) = (false, false, false, nil)
            didClose()
        }
        func expectOpening(until end: CFTimeInterval) {}
        func takeAsClosed() { if isOpen { close() } }
        func whenGone(_ body: @escaping () -> Void) { gone = body }
        func stepHighlight(_ delta: Int) { if isOpen { highlight = ((highlight ?? 0) + delta + 5) % 5 } }
        func jumpHighlight(_ index: Int) { highlight = index }
        func setHighlight(_ target: Target) {}
        func hover(at point: CGPoint) -> Bool { false }
        func item(at point: CGPoint) -> Target? { nil }
        func isCurrentDesktop(_ target: Target) -> Bool { false }
        func isOnWorkingDisplay(_ display: CGDirectDisplayID?, _ frame: CGRect) -> Bool { true }
        func activateHighlight(optionClick: Bool, fallback: @escaping (SkyLight.SpaceID) -> Void) { highlight.map { chosen.append($0) } }
    }

    private let forward: UInt32 = 1, backward: UInt32 = 2
    private var bar: Bar!
    private var shortcut: SpaceSwitcherController!
    private var isHeld = true

    override func setUp() async throws {
        bar = Bar()
        isHeld = true
        start(isInWindowManager: true)
    }

    private func start(isInWindowManager: Bool) {
        shortcut = SpaceSwitcherController(outside: .init(modifierIsDown: { [unowned self] in isHeld },
                                                          toggleMissionControl: { [unowned self] in bar.toggled += 1 },
                                                          isInWindowManager: isInWindowManager, takesInput: false))
        shortcut.bar = bar
        shortcut.isMissionControlOpen = { [unowned self] in bar.isOpen }
        bar.didClose = { [unowned self] in shortcut.missionControlDidClose() }
    }

    override func tearDown() async throws { shortcut?.missionControlDidClose() }

    /// ⌥ is up again before anyone looks.
    func testAQuickTapWithMissionControlOpen() async {
        bar.open(expanded: true)
        shortcut.missionControlDidOpen()
        isHeld = false
        shortcut.hotKey(forward)
        await until { [self] in !bar.chosen.isEmpty }
        await pause(0.1)
        XCTAssertEqual(bar.chosen, [1])
    }

    func testAQuickTapWithOnlyTitlesShown() async {
        bar.open(expanded: false)
        shortcut.missionControlDidOpen()
        isHeld = false
        shortcut.hotKey(forward)
        await pause(0.1)
        XCTAssertEqual(bar.chosen, [])
        bar.isExpanded = true
        await until { [self] in !bar.chosen.isEmpty }
        XCTAssertEqual(bar.chosen, [1])
    }

    func testPressesAddUpUntilTheBarExpands() async {
        shortcut.hotKey(forward)
        shortcut.hotKey(forward)
        shortcut.hotKey(forward)
        shortcut.hotKey(backward)
        bar.open(expanded: true)
        await until { [self] in bar.hasHighlight }
        await pause(0.1)
        XCTAssertEqual(bar.highlight, 2)
        XCTAssertEqual(bar.chosen, [])
        isHeld = false
        await until { [self] in !bar.chosen.isEmpty }
        XCTAssertEqual(bar.chosen, [2])
    }

    /// The wait for a bar that was closed again doesn't take the next one's steps.
    func testAnEarlierWaitLeavesTheNextSessionAlone() async {
        shortcut.hotKey(forward)
        bar.open(expanded: false)
        bar.close()
        shortcut.hotKey(forward)
        shortcut.hotKey(forward)
        bar.open(expanded: true)
        // Long enough for one look each: the first used to take both steps, and
        // the second to end what was left of them.
        await until { [self] in bar.highlight == 2 }
        await pause(0.015)
        XCTAssertEqual(bar.highlight, 2)
        shortcut.hotKey(forward)
        await until { [self] in bar.highlight == 3 }
        await pause(0.05)
        XCTAssertEqual(bar.highlight, 3)
    }

    /// ... nor ends it, once it has waited too long itself.
    func testAnEarlierWaitDoesNotEndTheNextSession() async {
        shortcut.hotKey(forward)
        await pause(2.5)
        bar.open(expanded: false)
        bar.close()
        shortcut.hotKey(forward)
        await pause(0.8) // the first wait is 3.3 s old
        shortcut.hotKey(forward) // adds up, if that one still goes on
        bar.open(expanded: true)
        await until { [self] in bar.hasHighlight }
        await pause(0.1)
        XCTAssertEqual(bar.highlight, 2)
        isHeld = false
        await until { [self] in !bar.chosen.isEmpty }
        XCTAssertEqual(bar.chosen, [2])
    }

    func testOpensAgainWhileItCloses() async {
        bar.open(expanded: true)
        shortcut.hotKey(forward)
        bar.isClosing = true
        shortcut.hotKey(forward)
        XCTAssertEqual(bar.toggled, 0, "not before it is gone")
        shortcut.hotKey(forward)
        bar.gone?()
        XCTAssertEqual(bar.toggled, 1)
        bar.open(expanded: true)
        await until { [self] in bar.hasHighlight }
        await pause(0.1)
        XCTAssertEqual(bar.highlight, 2)
        isHeld = false
        await until { [self] in !bar.chosen.isEmpty }
        XCTAssertEqual(bar.chosen, [2])
    }

    /// Mission Control was closing for some other reason as the shortcut was pressed.
    func testOpensAgainIfTheClosingShowsAfterThePress() async {
        bar.open(expanded: true)
        shortcut.hotKey(forward)
        bar.close()
        await until { [self] in bar.gone != nil }
        bar.gone?()
        XCTAssertEqual(bar.toggled, 1)
        bar.open(expanded: true)
        await until { [self] in bar.hasHighlight }
        await pause(0.1)
        XCTAssertEqual(bar.highlight, 1)
    }

    /// Turned off, or another shortcut chosen, while it waits.
    func testCancelledWhileItWaitsForTheClosing() async {
        bar.open(expanded: true)
        shortcut.hotKey(forward)
        bar.isClosing = true
        shortcut.hotKey(forward)
        shortcut.endSession()
        bar.gone?()
        XCTAssertEqual(bar.toggled, 0)
    }

    func testCancelledWhileItWaitsForTheBar() async {
        shortcut.hotKey(forward)
        shortcut.endSession()
        bar.open(expanded: true)
        shortcut.missionControlDidOpen() // by some other way
        await pause(0.1)
        XCTAssertNil(bar.highlight)
    }

    /// macOS dropped the request to open it.
    func testAsksAgainOnlyInTheSameSession() async {
        shortcut.hotKey(forward)
        await until { [self] in bar.toggled == 2 }
        XCTAssertEqual(bar.toggled, 2)
        shortcut.endSession()
        shortcut.missionControlDidOpen()
        await pause(0.9)
        XCTAssertEqual(bar.toggled, 2)
    }

    // MARK: macOS 26

    func testAQuickTapOnMacOS26() async {
        start(isInWindowManager: false)
        shortcut.hotKey(forward)
        isHeld = false
        await pause(0.1)
        bar.open(expanded: true)
        await until { [self] in !bar.chosen.isEmpty }
        await pause(0.1)
        XCTAssertEqual(bar.chosen, [1])
        XCTAssertEqual(bar.toggled, 1)
    }

    /// The wait of a session that ended leaves a Mission Control opened some other way alone.
    func testAnEarlierWaitDoesNotHighlightOnMacOS26() async {
        start(isInWindowManager: false)
        shortcut.hotKey(forward)
        bar.close()
        bar.open(expanded: true)
        shortcut.missionControlDidOpen()
        await pause(0.2)
        XCTAssertNil(bar.highlight)
    }

    /// ... and, when its time is up, doesn't make the next session forget that ⌥ was let go.
    func testAnEarlierWaitDoesNotKeepTheNextFromSwitchingOnMacOS26() async {
        start(isInWindowManager: false)
        shortcut.hotKey(forward)
        await pause(1.4)
        bar.open(expanded: false)
        bar.close()
        shortcut.hotKey(forward)
        isHeld = false
        await pause(0.9) // the first wait is over 2 s old
        XCTAssertEqual(bar.chosen, [])
        bar.open(expanded: true)
        await until(atMost: 3) { [self] in !bar.chosen.isEmpty }
        XCTAssertEqual(bar.chosen, [1])
    }
}
