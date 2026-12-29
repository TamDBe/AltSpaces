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

    /// One made-up desktop: "Desktop 4" on display A, as listed and as the window server has it.
    @MainActor private final class Names {
        static let id: SkyLight.SpaceID = 999_999_001 // there is none
        let names = ThumbnailNames()
        var list: [SpaceInfo], display = "A", asked: [String] = [], isOpen = true
        var windows: [CGWindowID] { names.windows(on: Self.id) }

        init(_ first: SpaceInfo, on screen: NSScreen) {
            list = [first]
            names.screenForDisplay = { _ in screen }
            names.spaces = { [weak self] in self?.list ?? [] }
            names.listWindows = { [] }
            names.name = { [weak self] in self?.asked.append("Desktop \($0.index)"); return ("Desktop \($0.index)", nil) }
            names.displayOfSpace = { [weak self] _ in self?.display }
            names.isMissionControlOpen = { [weak self] in self?.isOpen ?? false }
            names.start()
        }
        /// Dropped on another display. The list doesn't have it there yet.
        func drop(on new: String) {
            (display, asked) = (new, [])
            names.moved(Self.id)
        }
    }
    private func makeNames() throws -> Names {
        try XCTSkipUnless(MissionControlTree.isInWindowManager, "macOS 27 only")
        try XCTSkipUnless(SettingsStore.shared.showInMissionControl)
        let made = Names(desktop(Names.id, on: "A", index: 4), on: try XCTUnwrap(NSScreen.screens.first))
        XCTAssertFalse(made.windows.isEmpty)
        addTeardownBlock { @MainActor in made.names.closed(Names.id); made.list = [] }
        return made
    }

    func testNamedOnlyOnceItIsListedThere() async throws {
        let made = try makeNames(), before = made.windows
        made.drop(on: "B")
        made.names.update() // for some other reason
        await pause(0.05)
        XCTAssertEqual(made.windows, [], "no name rather than the old one")
        XCTAssertEqual(made.asked, [])
        made.list = [desktop(Names.id, on: "B", index: 1)]
        await until { !made.windows.isEmpty }
        XCTAssertFalse(made.windows.isEmpty)
        XCTAssertTrue(Set(made.windows).isDisjoint(with: before))
        XCTAssertEqual(made.asked.first, "Desktop 1")
    }

    /// The list takes longer than anyone looks closely. Mission Control is still open.
    func testNoOldNameHoweverLateTheList() async throws {
        let made = try makeNames()
        made.drop(on: "B")
        await pause(0.8)
        made.names.update()
        XCTAssertEqual(made.windows, [])
        XCTAssertEqual(made.asked, [])
        made.list = [desktop(Names.id, on: "B", index: 1)]
        await until { !made.windows.isEmpty } // by itself
        XCTAssertFalse(made.windows.isEmpty)
        XCTAssertEqual(made.asked.first, "Desktop 1")
    }

    /// Mission Control has closed meanwhile: the next update does it.
    func testALaterUpdateNamesIt() async throws {
        let made = try makeNames()
        made.isOpen = false
        made.drop(on: "B")
        await pause(0.8)
        XCTAssertEqual(made.windows, [])
        made.list = [desktop(Names.id, on: "B", index: 1)]
        made.names.update()
        XCTAssertFalse(made.windows.isEmpty)
        XCTAssertEqual(made.asked.first, "Desktop 1")
    }

    /// It went back while nobody looked (its display was unplugged, say), so it
    /// is never listed where it was dropped.
    func testNamedWhereItIsIfItWentElsewhere() async throws {
        let made = try makeNames()
        made.isOpen = false
        made.drop(on: "B")
        await pause(0.8)
        made.names.update()
        XCTAssertEqual(made.windows, [])
        made.display = "A"
        made.names.update()
        XCTAssertFalse(made.windows.isEmpty)
        XCTAssertEqual(made.asked.first, "Desktop 4")
    }

    /// Closed before it was listed: nothing of the move is left.
    func testClosedWhileItWaits() async throws {
        let made = try makeNames()
        made.isOpen = false
        made.drop(on: "B")
        made.names.closed(Names.id)
        made.names.update() // one of that number, as if it were new
        XCTAssertFalse(made.windows.isEmpty)
    }
}
