import AppKit
import XCTest
@testable import AltSpaces

/// A Space dropped on another display, without Mission Control.
@MainActor
final class SpaceMovesTests: XCTestCase {
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var displays: [SkyLight.SpaceID: String] = [1: "A", 2: "A", 3: "B"], windows: [CGWindowID] = [], asked = 0
        var hidden: [CGWindowID] { lock.withLock { windows } }
        var looks: Int { lock.withLock { asked } }
        func put(_ id: SkyLight.SpaceID, on display: String?) { lock.withLock { displays[id] = display } }
        var api: SpaceMoves.Server {
            .init(display: { id in self.lock.withLock { self.asked += 1; return self.displays[id] } },
                  hide: { ids in self.lock.withLock { self.windows += ids } })
        }
    }

    private let server = Server()
    private var moves: SpaceMoves!
    private var moved: [SkyLight.SpaceID] = []

    override func setUp() async throws {
        moves = SpaceMoves(server: server.api, patience: 0.1)
        moves.onMove = { [unowned self] in moved.append($0) }
    }
    override func tearDown() async throws {
        moves.end()
        await until { [self] in !moves.isWatching }
    }
    /// All of them were looked at, twice.
    private func lookedAround() async {
        let before = server.looks
        await until { [self] in server.looks >= before + 7 }
    }

    func testHidesTheLabelsOfTheOneThatMoved() async {
        moves.begin([1: [10, 11], 2: [20], 3: [30]])
        await lookedAround()
        XCTAssertEqual(server.hidden, [])
        server.put(1, on: "B")
        await until { [self] in !moved.isEmpty }
        await lookedAround()
        XCTAssertEqual(server.hidden, [10, 11])
        XCTAssertEqual(moved, [1])
    }

    /// Drawing the thumbnail doesn't wait for our main thread.
    func testHidesThemWhileTheMainThreadIsBusy() async {
        moves.begin([1: [10]])
        await lookedAround()
        server.put(1, on: "B")
        let end = Date() + 10
        while server.hidden.isEmpty, Date() < end { usleep(1000) }
        XCTAssertEqual(server.hidden, [10])
        XCTAssertEqual(moved, [])
    }

    func testThereAndBackWithNewLabels() async {
        moves.begin([1: [10]])
        await lookedAround()
        server.put(1, on: "B")
        await until { [self] in moved.count == 1 }
        moves.setLabels([1: [12]])
        server.put(1, on: "A")
        await until { [self] in moved.count == 2 }
        XCTAssertEqual(server.hidden, [10, 12])
        XCTAssertEqual(moved, [1, 1])
    }

    /// Dropped where it was, or elsewhere on the same display.
    func testNothingHappensOnTheSameDisplay() async {
        moves.begin([1: [10], 2: [20], 3: [30]])
        await lookedAround()
        server.put(1, on: nil) // no answer
        await lookedAround()
        server.put(1, on: "A")
        await lookedAround()
        moves.end()
        await until { [self] in !moves.isWatching }
        XCTAssertEqual(server.hidden, [])
        XCTAssertEqual(moved, [])
    }

    /// The Space comes through a little after the drop; then nobody looks any more.
    func testLooksOnForAWhileAfterTheDrop() async {
        moves.begin([1: [10]])
        await lookedAround()
        moves.end()
        server.put(1, on: "B")
        await until { [self] in !moved.isEmpty }
        XCTAssertEqual(moved, [1])
        await until { [self] in !moves.isWatching }
        XCTAssertFalse(moves.isWatching)
        await pause(0.05)
        let looks = server.looks
        await pause(0.1)
        XCTAssertEqual(server.looks, looks)
        // The next drag starts from where they are now.
        moves.begin([1: [10]])
        await lookedAround()
        XCTAssertEqual(moved, [1])
    }

    // MARK: Its name in the thumbnail

    private func desktop(_ id: SkyLight.SpaceID, on display: String, index: Int) -> SpaceInfo {
        SpaceInfo(id: id, uuid: "test-\(id)", kind: .desktop, displayUUID: display, displayNumber: 1, index: index, isCurrent: false)
    }

    func testNamedOnlyOnceItIsListedThere() async throws {
        try XCTSkipUnless(MissionControlTree.isInWindowManager, "macOS 27 only")
        try XCTSkipUnless(SettingsStore.shared.showInMissionControl)
        let id: SkyLight.SpaceID = 999_999_001 // there is none
        let names = ThumbnailNames(), screen = try XCTUnwrap(NSScreen.screens.first)
        var list = [desktop(id, on: "A", index: 4)], display = "A", asked: [String] = []
        names.screenForDisplay = { _ in screen }
        names.spaces = { list }
        names.listWindows = { [] }
        names.name = { asked.append("Desktop \($0.index)"); return ("Desktop \($0.index)", nil) }
        names.displayOfSpace = { _ in display }
        names.start()
        let before = names.windows(on: id)
        XCTAssertFalse(before.isEmpty)
        display = "B"
        asked = []
        names.moved(id)
        names.update() // for some other reason
        await pause(0.05)
        XCTAssertEqual(names.windows(on: id), [], "no name rather than the old one")
        XCTAssertEqual(asked, [])
        list = [desktop(id, on: "B", index: 1)]
        await until { !names.windows(on: id).isEmpty }
        XCTAssertFalse(names.windows(on: id).isEmpty)
        XCTAssertTrue(Set(names.windows(on: id)).isDisjoint(with: before))
        XCTAssertEqual(asked.first, "Desktop 1")
        list = []
        display = ""
        names.moved(id) // takes its windows away
        await pause(0.6)
    }
}
