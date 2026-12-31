import XCTest
@testable import AltSpaces

/// Switches through Mission Control that overlap, without Mission Control.
@MainActor
final class SwitchRequestsTests: XCTestCase {
    /// Opens and closes with a delay, as the real one: asked while it opens or
    /// closes, it turns round.
    @MainActor private final class Control {
        var isOpen = false
        var log: [String] = []
        var current = 0
        var ignoresPresses = false
        private var changes = 0
        private func become(_ open: Bool, after seconds: Double) {
            changes += 1
            let change = changes
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { if self.changes == change { self.isOpen = open } } }
        }
        private var wantsOpen = false
        func toggle() {
            wantsOpen.toggle()
            log.append(wantsOpen ? "open" : "close")
            become(wantsOpen, after: wantsOpen ? 0.1 : 0.13)
        }
        func press(_ space: Int) -> Bool {
            guard isOpen, wantsOpen else { return false }
            log.append("press \(space)")
            guard !ignoresPresses else { return true }
            wantsOpen = false
            become(false, after: 0.13)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self.current = space } }
            return true
        }
        func pick(_ space: Int) -> MissionControlPick {
            MissionControlPick(isOpen: { self.isOpen }, toggle: toggle, press: { self.press(space) }, isThere: { self.current == space })
        }
    }

    private let control = Control(), requests = SwitchRequests()
    private var results: [String] = []

    /// A switch on another display.
    private func far(_ space: Int) {
        requests.begin { [self] _ in
            { [self] request in
                let arrived = await control.pick(space).run(for: request)
                results.append("\(space) \(arrived ? "arrived" : request.isCancelled ? "cancelled" : "failed")")
            }
        }
    }
    /// One on the pointer's own display, by its shortcut.
    private func near(_ space: Int) {
        requests.begin { [self] isLate in
            control.log.append("\(isLate ? "late " : "")key \(space)")
            return nil
        }
    }
    /// All of them are through, and Mission Control is as they leave it. Then
    /// nothing more may happen.
    private func finished(_ count: Int, isOpen: Bool = false) async {
        await until { [self] in results.count == count && control.isOpen == isOpen }
        await pause(0.4)
    }

    func testOneSwitch() async {
        far(1)
        await finished(1)
        XCTAssertEqual(control.log, ["open", "press 1"])
        XCTAssertEqual(results, ["1 arrived"])
        XCTAssertFalse(control.isOpen)
        near(2)
        XCTAssertEqual(control.log.last, "key 2", "at once")
    }

    /// The first may not even have Mission Control open yet.
    func testTwoOnAnotherDisplayAtOnce() async {
        far(1)
        far(2)
        await finished(2)
        XCTAssertEqual(control.log, ["open", "close", "open", "press 2"])
        XCTAssertEqual(results, ["1 cancelled", "2 arrived"])
        XCTAssertEqual(control.current, 2)
        XCTAssertFalse(control.isOpen)
    }

    /// The first is pressed already: its Mission Control is closing.
    func testASecondWhileTheFirstArrives() async {
        far(1)
        await until { [self] in control.log.count == 2 }
        XCTAssertEqual(control.log, ["open", "press 1"])
        far(2)
        await finished(2)
        XCTAssertEqual(control.log, ["open", "press 1", "open", "press 2"])
        XCTAssertEqual(control.current, 2)
        XCTAssertFalse(control.isOpen)
    }

    func testAnotherDisplayThenThisOne() async {
        far(1)
        near(5)
        XCTAssertEqual(control.log, [], "not over a Mission Control that opens")
        await until { [self] in control.log.last == "late key 5" }
        await finished(1)
        XCTAssertEqual(control.log, ["open", "close", "late key 5"])
        XCTAssertEqual(results, ["1 cancelled"])
        XCTAssertFalse(control.isOpen)
    }

    func testOnlyTheLastOfManyCounts() async {
        far(1)
        far(2)
        near(5)
        far(3)
        await finished(2)
        XCTAssertEqual(control.log, ["open", "close", "open", "press 3"])
        XCTAssertEqual(results, ["1 cancelled", "3 arrived"])
    }

    /// ⌥Tab while Mission Control opens for a switch: it is the user's now.
    func testHandedOver() async {
        far(1)
        requests.handOver()
        await finished(1, isOpen: true)
        XCTAssertEqual(control.log, ["open"])
        XCTAssertTrue(control.isOpen)
        XCTAssertEqual(results, ["1 cancelled"])
    }

    func testClosesWhatIgnoredThePress() async {
        control.ignoresPresses = true
        let pick = MissionControlPick(isOpen: { self.control.isOpen }, toggle: control.toggle, press: { self.control.press(1) }, isThere: { false },
                                      pause: { try? await Task.sleep(for: .seconds($0 / 4)) })
        requests.begin { _ in { [self] in results.append("\(await pick.run(for: $0))") } }
        await finished(1)
        XCTAssertEqual(control.log, ["open", "press 1", "close"])
        XCTAssertEqual(results, ["false"])
        XCTAssertFalse(control.isOpen)
    }
}

/// Switches step by step that overlap, without the Dock.
@MainActor
final class SpaceStepsTests: XCTestCase {
    /// Eight Spaces. One slides in a moment after its swipe has ended.
    @MainActor private final class Display {
        var current = 0, isSwiping = false, overlaps = 0, isReversed = false
        var swipes: [Int] = []
        func swipe(_ direction: Int) async {
            if isSwiping { overlaps += 1 }
            isSwiping = true
            swipes.append(direction)
            try? await Task.sleep(for: .milliseconds(60))
            isSwiping = false
            let step = isReversed ? -direction : direction
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                MainActor.assumeIsolated { self.current = min(max(self.current + step, 0), 7) }
            }
        }
    }

    private let display = Display(), requests = SwitchRequests()
    private var done = 0
    /// Where the display was as each switch started.
    private var starts: [Int] = []

    private func go(to space: Int, attempts: Int = 3) {
        requests.begin { [self] _ in
            starts.append(display.current)
            let steps = SpaceSteps(stepsLeft: { [self] in space - display.current }, step: display.swipe, interval: 0.06, attempts: attempts)
            return { [self] request in
                await steps.run(for: request)
                done += 1
            }
        }
    }

    func testSwipesThere() async {
        go(to: 3)
        await until { [self] in done == 1 }
        XCTAssertEqual(display.swipes, [1, 1, 1])
        XCTAssertEqual(display.current, 3)
    }

    func testTurnsRoundIfItWentTheOtherWay() async {
        display.current = 3
        display.isReversed = true
        go(to: 4)
        await until { [self] in done == 1 }
        XCTAssertEqual(display.swipes, [1, -1, -1])
        XCTAssertEqual(display.current, 4)
    }

    /// The new one waits for the swipe that is under way, and counts from where that ends.
    func testAnotherTargetDuringASwipe() async {
        go(to: 5)
        await until { [self] in display.isSwiping }
        go(to: 0)
        await until { [self] in done == 2 }
        XCTAssertEqual(display.overlaps, 0)
        XCTAssertEqual(starts, [0, 1])
        XCTAssertEqual(display.swipes, [1, -1])
        XCTAssertEqual(display.current, 0)
    }

    func testOnlyTheLastOfManyTargetsCounts() async {
        go(to: 5)
        await until { [self] in display.isSwiping }
        go(to: 0)
        go(to: 7)
        go(to: 2)
        await until { [self] in done == 2 }
        await pause(0.3)
        XCTAssertEqual(display.overlaps, 0)
        XCTAssertEqual(starts, [0, 1])
        XCTAssertEqual(display.swipes, [1, 1])
        XCTAssertEqual(display.current, 2)
    }

    /// By the keyboard shortcuts. The first has taken its step, but the display
    /// still shows the old Space, which is the one chosen next.
    func testBackAgainWhileItStillSlides() async {
        go(to: 1, attempts: 1)
        await until { [self] in display.swipes == [1] && !display.isSwiping }
        XCTAssertEqual(display.current, 0)
        go(to: 0, attempts: 1)
        await until { [self] in done == 2 }
        await pause(0.3)
        XCTAssertEqual(starts, [0, 1])
        XCTAssertEqual(display.swipes, [1, -1])
        XCTAssertEqual(display.current, 0)
    }
}
