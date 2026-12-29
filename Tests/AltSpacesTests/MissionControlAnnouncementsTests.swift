import XCTest
@testable import AltSpaces

@MainActor
final class MissionControlAnnouncementsTests: XCTestCase {
    typealias Event = MissionControlAnnouncements.Event
    typealias Trust = MissionControlAnnouncements.Trust

    func testKnowsMissionControlFromEverythingElse() {
        XCTAssertEqual(Event("AXExposeShowAllWindows"), .opens)
        XCTAssertEqual(Event("AXExposeExit"), .closes)
        XCTAssertNil(Event("AXUIElementDestroyed"))
    }

    func testTrustsOnlyAnnouncedOpenings() {
        var trust = Trust()
        XCTAssertFalse(trust.isEarned)
        trust.heard(.closes, at: 5)
        XCTAssertFalse(trust.isEarned)
        trust.heard(.opens, at: 10)
        XCTAssertTrue(trust.isEarned)
    }

    func testKeepsTrustWhileOpeningsAreAnnounced() {
        var trust = Trust()
        trust.heard(.opens, at: 10) // a little before the bar was seen
        trust.closed(opened: 10.3)
        XCTAssertTrue(trust.isEarned)
        trust.heard(.opens, at: 20.4) // or after
        trust.closed(opened: 20)
        XCTAssertTrue(trust.isEarned)
    }

    func testLosesTrustWhenAnOpeningWasNotAnnounced() {
        var trust = Trust()
        trust.heard(.opens, at: 10)
        trust.closed(opened: 10.1)
        trust.closed(opened: 30)
        XCTAssertFalse(trust.isEarned)
        trust.heard(.opens, at: 40)
        XCTAssertTrue(trust.isEarned)
    }
}
