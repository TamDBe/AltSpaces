import Combine
import XCTest
@testable import AltSpaces

final class SpaceTests: XCTestCase {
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

    /// Measured on macOS 27.3.1: positions are centers.
    func testGoldenGateThumbnailFrames() {
        let raw = CGRect(x: 178.5, y: 95.5, width: 169, height: 129)
        XCTAssertEqual(MissionControlTree.thumbnailFrame(raw, in: CGRect(x: 0, y: 0, width: 1728, height: 164)),
                       CGRect(x: 94, y: 31, width: 169, height: 129))
        let title = MissionControlTree.thumbnailFrame(CGRect(x: 515.5, y: -0.5, width: 169, height: 129),
                                                      in: CGRect(x: 0, y: 0, width: 1728, height: 72))
        XCTAssertEqual(title.midX, 515.5)
        XCTAssertLessThanOrEqual(title.height, BarItem.collapsedHeight)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1728, height: 72).contains(title))
    }

    func testLegacyListDefaultsToMainDisplay() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","name":"Writing"}"#
        let entry = try JSONDecoder().decode(DefaultSpace.self, from: Data(json.utf8))
        XCTAssertEqual(entry.display, 1)
        XCTAssertNil(entry.style)
    }

    @MainActor
    func testProfileEditsPersistAndClear() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let space = desktop(1)
        let store = SpaceStore(fileURL: file)
        let style = SpaceStyle(fontFamily: "Georgia", bubble: [])
        store.update(space, name: "  Writing\n", style: style)
        let reopened = SpaceStore(fileURL: file)
        XCTAssertEqual(reopened.displayName(for: space), "Writing")
        XCTAssertEqual(reopened.style(for: space), style)
        reopened.update(space, name: " ", style: SpaceStyle())
        let cleared = SpaceStore(fileURL: file)
        XCTAssertEqual(cleared.displayName(for: space), "Desktop 1")
        XCTAssertNil(cleared.style(for: space))
    }

    @MainActor
    func testUnreadableStorePreservesOriginalBytesForSingleAndBatchEdits() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = Data(#"{"valid":{"name":"Keep me"},"damaged":"#.utf8)
        try original.write(to: file)

        let store = SpaceStore(fileURL: file)
        XCTAssertNotNil(store.readError)
        let space = desktop(1)
        let plan = DefaultSpacePlan(entries: [1], desktops: [1], connected: [1])
        XCTAssertFalse(store.update(space, name: "Rename", style: nil))
        XCTAssertEqual(store.apply([DefaultSpace(name: "Default")], to: [space], using: plan, overwrite: true),
                       .failed(try XCTUnwrap(store.readError)))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertTrue(store.profiles.isEmpty)
    }

    @MainActor
    func testFailedWriteDoesNotPublishUnsavedNames() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = SpaceStore(fileURL: parent.appendingPathComponent("spaces.json"))
        try Data().write(to: parent)

        XCTAssertFalse(store.update(desktop(1), name: "Unsaved", style: nil))
        XCTAssertNotNil(store.writeError)
        XCTAssertTrue(store.profiles.isEmpty)

        // Writable again: the same edit goes through, without a relaunch.
        try FileManager.default.removeItem(at: parent)
        XCTAssertTrue(store.update(desktop(1), name: "Saved", style: nil))
        XCTAssertNil(store.writeError)
        XCTAssertEqual(store.displayName(for: desktop(1)), "Saved")
        XCTAssertEqual(SpaceStore(fileURL: parent.appendingPathComponent("spaces.json")).displayName(for: desktop(1)), "Saved")
    }

    /// A list with nothing to change doesn't report an earlier edit that failed.
    @MainActor
    func testBatchReportsOnlyItsOwnFailure() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = SpaceStore(fileURL: parent.appendingPathComponent("spaces.json"))
        try Data().write(to: parent)
        let plan = DefaultSpacePlan(entries: [1], desktops: [1], connected: [1])
        XCTAssertFalse(store.update(desktop(1), name: "Unsaved", style: nil))
        let error = try XCTUnwrap(store.writeError)

        XCTAssertEqual(store.apply([DefaultSpace(name: "")], to: [desktop(1)], using: plan, overwrite: false), .saved(0))
        XCTAssertEqual(store.apply([DefaultSpace(name: "Work")], to: [desktop(1)], using: plan, overwrite: false), .failed(error))
        XCTAssertTrue(store.profiles.isEmpty)
    }

    @MainActor
    func testBatchPreservesCustomizationsUntilOverwriteAndPublishesOnce() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SpaceStore(fileURL: file)
        let spaces = [desktop(1), desktop(2)]
        let custom = SpaceStyle(fontFamily: "Georgia")
        store.update(spaces[0], name: "Mine", style: nil)
        store.update(spaces[1], name: "", style: custom)
        let plan = DefaultSpacePlan(entries: [1, 1], desktops: [1, 1], connected: [1])
        var entries = [DefaultSpace(name: "Work"), DefaultSpace(name: "Play")]
        let style = SpaceStyle(bubble: [])
        entries[0].style = style
        entries[1].style = style
        var changes = 0
        let subscription = store.$profiles.dropFirst().sink { _ in changes += 1 }
        defer { subscription.cancel() }
        XCTAssertEqual(store.apply(entries, to: spaces, using: plan, overwrite: false), .saved(2))
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(store.displayName(for: spaces[0]), "Mine")
        XCTAssertEqual(store.style(for: spaces[0]), style)
        XCTAssertEqual(store.displayName(for: spaces[1]), "Play")
        XCTAssertEqual(store.style(for: spaces[1]), custom)
        XCTAssertEqual(store.apply(entries, to: spaces, using: plan, overwrite: false), .saved(0))
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(store.apply(entries, to: spaces, using: plan, overwrite: true), .saved(2))
        XCTAssertEqual(changes, 2)
        let saved = SpaceStore(fileURL: file)
        XCTAssertEqual(saved.displayName(for: spaces[0]), "Work")
        XCTAssertEqual(saved.style(for: spaces[1]), style)

        entries[0].style = nil
        entries[1].style = nil
        entries[1].name = ""
        XCTAssertEqual(saved.apply(entries, to: spaces, using: plan, overwrite: true), .saved(1))
        XCTAssertNil(saved.style(for: spaces[0]))
        XCTAssertEqual(saved.style(for: spaces[1]), style)
    }

    @MainActor
    func testSettingsPersistAndResetWithinTheirOriginalScope() async throws {
        let suite = "AltSpacesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.spaceSwitcherShortcut = .controlOptionTab
        settings.showFlash = false
        settings.defaultSpaces = [DefaultSpace(name: "Writing", display: 2)]
        settings.createSpacesAtLaunch = true
        settings.overwriteNames = true

        let loaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(loaded.spaceSwitcherShortcut, .controlOptionTab)
        XCTAssertFalse(loaded.showFlash)
        loaded.restoreGeneral()
        XCTAssertEqual(loaded.spaceSwitcherShortcut, .optionTab)
        loaded.restoreLabels()
        XCTAssertTrue(loaded.showFlash)
        XCTAssertTrue(loaded.createSpacesAtLaunch)
        loaded.restoreAll()
        XCTAssertFalse(loaded.createSpacesAtLaunch)
        XCTAssertFalse(loaded.overwriteNames)
        XCTAssertEqual(loaded.defaultSpaces, settings.defaultSpaces)
        XCTAssertEqual(SettingsStore(defaults: defaults).defaultSpaces, settings.defaultSpaces)
    }

    private func desktop(_ index: Int) -> SpaceInfo {
        SpaceInfo(id: UInt64(index), uuid: "test-\(index)", kind: .desktop, displayUUID: "Main",
                  displayNumber: 1, index: index, isCurrent: index == 1)
    }
}
