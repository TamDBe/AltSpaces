import AppKit
import XCTest
@testable import AltSpaces

@MainActor
final class MenuBarNamesTests: XCTestCase {
    /// As AppKit's: a copy's window knows its item, and that its display.
    private final class Item: NSObject {
        @objc let _displayIdentifier: String?
        init(_ display: String?) { _displayIdentifier = display }
    }
    private final class Copy: NSObject {
        @objc let statusItem: NSObject?
        init(_ item: NSObject?) { statusItem = item }
    }

    /// The copies for a menu bar that isn't in use lie outside all screens.
    func testACopyKnowsItsDisplay() throws {
        let display = try XCTUnwrap(Displays.uuid(of: CGMainDisplayID()))
        XCTAssertEqual(MenuBarNames.itemDisplay(of: Copy(Item(display))), display)
    }

    func testAnythingElseIsNoAnswer() {
        XCTAssertNil(MenuBarNames.itemDisplay(of: Copy(Item(nil))))
        XCTAssertNil(MenuBarNames.itemDisplay(of: Copy(Item("Main"))))
        XCTAssertNil(MenuBarNames.itemDisplay(of: Copy(NSObject())), "an item that doesn't say")
        XCTAssertNil(MenuBarNames.itemDisplay(of: Copy(nil)))
        XCTAssertNil(MenuBarNames.itemDisplay(of: NSObject()), "a window without an item")
    }
}
