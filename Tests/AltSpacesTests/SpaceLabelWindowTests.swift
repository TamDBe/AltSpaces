import AppKit
import XCTest
@testable import AltSpaces

/// The windows with a Space's name, on the desktop and on arrival.
@MainActor
final class SpaceLabelWindowTests: XCTestCase {
    /// Else macOS moves it to the active desktop, where it shows for a moment.
    func testGoesWithItsSpaceWhenThatIsClosed() throws {
        try XCTSkipUnless(MissionControlTree.isInWindowManager, "macOS 27 only")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { window.close() }
        window.orderFrontRegardless()
        SpaceLabelWindow.bind(window)
        // It is passed on to the window server a little later.
        let id = CGWindowID(window.windowNumber), end = Date() + 5
        while !SkyLight.isBoundToSpace(id), Date() < end { RunLoop.main.run(until: Date() + 0.02) }
        XCTAssertTrue(SkyLight.isBoundToSpace(id))
    }
}
