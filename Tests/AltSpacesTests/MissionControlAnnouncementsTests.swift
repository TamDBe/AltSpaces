import XCTest
@testable import AltSpaces

@MainActor
final class MissionControlAnnouncementsTests: XCTestCase {
    typealias Event = MissionControlAnnouncements.Event
    typealias Trust = MissionControlAnnouncements.Trust

    typealias Repeater = MissionControlAnnouncements.Repeater

    func testKnowsMissionControlFromEverythingElse() {
        XCTAssertEqual(Event("AXExposeShowAllWindows"), .opens)
        XCTAssertEqual(Event("AXExposeShowFrontWindows"), .opensOther)
        XCTAssertEqual(Event("AXExposeShowDesktop"), .opensOther)
        XCTAssertEqual(Event("AXExposeExit"), .closes)
        XCTAssertNil(Event("AXUIElementDestroyed"))
    }

    func testAnnouncementAloneEarnsNoTrust() {
        var trust = Trust()
        trust.heard(.opens, at: 10)
        XCTAssertFalse(trust.isEarned)
        trust.opened(at: 10.1)
        XCTAssertTrue(trust.isEarned)
    }

    func testAppExposeAndShowDesktopEarnNoTrust() {
        var trust = Trust()
        trust.heard(.opensOther, at: 10)
        trust.opened(at: 10.1) // Mission Control, unannounced
        XCTAssertFalse(trust.isEarned)
        trust.heard(.opensOther, at: 10.2)
        XCTAssertFalse(trust.isEarned)
    }

    func testAnnouncementOfAnEarlierOpeningEarnsNoTrust() {
        var trust = Trust()
        trust.heard(.opens, at: 10)
        trust.heard(.closes, at: 10.2) // before it was seen
        trust.opened(at: 10.5)
        XCTAssertFalse(trust.isEarned)

        trust = Trust()
        trust.heard(.opens, at: 20)
        trust.opened(at: 30)
        XCTAssertFalse(trust.isEarned)
    }

    func testKeepsTrustWhileOpeningsAreAnnounced() {
        var trust = Trust()
        trust.heard(.opens, at: 10)
        trust.opened(at: 10.1)
        trust.heard(.closes, at: 12)
        trust.closed()
        XCTAssertTrue(trust.isEarned)
        trust.opened(at: 20) // seen first this time
        trust.heard(.opens, at: 20.1)
        trust.closed()
        XCTAssertTrue(trust.isEarned)
    }

    func testKeepsTrustWhenItReopensBeforeTheCloseIsNoticed() {
        var trust = Trust()
        trust.heard(.opens, at: 10)
        trust.opened(at: 10.1)
        trust.heard(.closes, at: 11)
        trust.heard(.opens, at: 11.05)
        trust.closed()
        trust.opened(at: 11.2)
        trust.closed()
        XCTAssertTrue(trust.isEarned)
    }

    func testLosesTrustWhenAnOpeningWasNotAnnounced() {
        var trust = Trust()
        trust.heard(.opens, at: 10)
        trust.opened(at: 10.1)
        trust.heard(.closes, at: 12)
        trust.closed()
        trust.opened(at: 30)
        trust.closed()
        XCTAssertFalse(trust.isEarned)
    }

    func testAnEarlierRoundDoesNotEndALaterOne() async throws {
        let repeater = Repeater()
        var early = 0, late = 0
        repeater.start(for: 0.1) { early += 1; return false }
        let stopped = early
        repeater.start(for: 60) { late += 1; return false }
        try await Task.sleep(nanoseconds: 300_000_000) // the first one's time is up
        let before = late
        for _ in 0..<500 where late == before { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertGreaterThan(late, before)
        XCTAssertEqual(early, stopped)
        repeater.stop()
    }

    func testStopsOnceDoneOrTold() async throws {
        let repeater = Repeater()
        var looks = 0
        repeater.start(for: 60) { looks += 1; return true }
        XCTAssertEqual(looks, 1)
        repeater.start(for: 60) { looks += 1; return false }
        repeater.stop()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(looks, 2)
    }
}
