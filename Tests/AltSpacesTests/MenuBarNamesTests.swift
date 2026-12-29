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

    private let main = "00000000-0000-0000-0000-00000000000A", other = "00000000-0000-0000-0000-00000000000B"

    /// The copies for a menu bar that isn't in use lie outside all screens.
    func testACopyKnowsItsDisplay() {
        func display(_ said: String) -> String? { MenuBarNames.itemDisplay(of: Copy(Item(said)), among: [main, other]) }
        XCTAssertEqual(display(main), main)
        XCTAssertEqual(display(other), other)
        XCTAssertEqual(display(other.lowercased()), other.lowercased())
    }

    func testAnythingElseIsNoAnswer() {
        func display(_ window: NSObject, among displays: [String]) -> String? { MenuBarNames.itemDisplay(of: window, among: displays) }
        XCTAssertNil(display(Copy(Item(other)), among: [main]), "disconnected")
        XCTAssertNil(display(Copy(Item(main)), among: []))
        XCTAssertNil(display(Copy(Item("Main")), among: [main, other]))
        XCTAssertNil(display(Copy(Item(nil)), among: [main]))
        XCTAssertNil(display(Copy(NSObject()), among: [main]), "an item that doesn't say")
        XCTAssertNil(display(Copy(nil), among: [main]))
        XCTAssertNil(display(NSObject(), among: [main]), "a window without an item")
    }
}
