import XCTest
@testable import AltSpaces

final class DefaultSpacePlanTests: XCTestCase {
    func testInterleavedDisplaysKeepTheirOwnOrder() {
        let plan = DefaultSpacePlan(entries: [2, 1, 2, 1, 2], desktops: [1, 2, 2, 1, 1], connected: [1, 2])
        XCTAssertEqual(plan.pairs.map(\.entry), [1, 3, 0, 2])
        XCTAssertEqual(plan.pairs.map(\.desktop), [0, 3, 1, 2])
        XCTAssertEqual(plan.missing, [2: 1])
        XCTAssertTrue(plan.absent.isEmpty)
    }

    func testDisconnectedDisplaysAreSkippedAndReportedOnce() {
        let plan = DefaultSpacePlan(entries: [4, 1, 3, 4, 1], desktops: [], connected: [1, 2])
        XCTAssertTrue(plan.pairs.isEmpty)
        XCTAssertEqual(plan.missing, [1: 2])
        XCTAssertEqual(plan.absent, [3, 4])
    }

    func testEmptyListLeavesExistingDesktopsAlone() {
        let plan = DefaultSpacePlan(entries: [], desktops: [1, 2], connected: [1, 2])
        XCTAssertTrue(plan.pairs.isEmpty)
        XCTAssertTrue(plan.missing.isEmpty)
        XCTAssertTrue(plan.absent.isEmpty)
    }
}
