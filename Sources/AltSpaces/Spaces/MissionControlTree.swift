import AppKit
import ApplicationServices
import os

/// Where Mission Control's accessibility elements are.
///
/// Up to macOS 26 the Dock has them ("mc.spaces.list" and so on) and says when
/// Mission Control opens and closes. On macOS 27 WindowManager has them, and
/// neither says anything: the elements are simply there while it is open.
enum MissionControlTree {
    static let isInWindowManager: Bool = {
        if #available(macOS 27, *) { return true }
        return false
    }()

    static var owner: NSRunningApplication? {
        guard isInWindowManager else {
            return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        }
        // Asked for many times a second there, and each look is a request to
        // another process: kept until it quits.
        return windowManager.withLock { known in
            if known?.isTerminated != false {
                known = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first
            }
            return known
        }
    }
    private static let windowManager = OSAllocatedUnfairLock<NSRunningApplication?>(uncheckedState: nil)

    static var root: AXUIElement? { owner.map { AXUIElementCreateApplication($0.processIdentifier) } }

    /// How many elements it has, in one request. nil if the process is gone.
    static func childCount(of root: AXUIElement) -> Int? {
        var count: CFIndex = 0
        switch AXUIElementGetAttributeValueCount(root, kAXChildrenAttribute as CFString, &count) {
        case .success: return count
        case .invalidUIElement, .cannotComplete: return nil
        default: return 0
        }
    }

    /// For label windows in front of app windows. On macOS 27 Mission Control's
    /// thumbnails show those labels too, so names would be there twice: transient
    /// windows aren't shown. But only while it is open: when AltSpaces becomes the
    /// active app (arriving where its Settings window is, say), macOS pulls its
    /// transient windows onto the active Space, and names show that shouldn't.
    /// `isOpen` is nil if that can't be known (without Accessibility access).
    static func floatingLabelBehavior(inMissionControl isOpen: Bool?, isInWindowManager: Bool = isInWindowManager) -> NSWindow.CollectionBehavior {
        (isOpen ?? true) && isInWindowManager ? .transient : .stationary
    }

    /// The frame for such a window on `screen`, with a name `size` of the
    /// display's height big. On macOS 27 a thumbnail leaves out every app window
    /// that lies within another one, however transparent (measured on 27.3.1):
    /// one as large as the display would empty it. So there it's as high as needed.
    static func floatingLabelFrame(_ screen: CGRect, size: CGFloat, position: CGFloat, isBand: Bool = isInWindowManager) -> CGRect {
        guard isBand else { return screen }
        // Names have a third of the display at most, and a shadow around them.
        let height = (min(size * 1.3, 1.0 / 3) * screen.height + 48).rounded()
        let middle = screen.maxY - position * screen.height
        let bottom = min(max(middle - height / 2, screen.minY), screen.maxY - height).rounded()
        return CGRect(x: screen.minX, y: bottom, width: screen.width, height: height)
    }

    /// Fits the window, whose content is a view as large as the display.
    @MainActor static func layOutFloatingLabel(_ window: NSWindow, on screen: CGRect, size: CGFloat, position: CGFloat) {
        let frame = floatingLabelFrame(screen, size: size, position: position)
        if window.frame != frame { window.setFrame(frame, display: false) }
        guard let host = window.contentView?.subviews.first else { return }
        host.frame = CGRect(x: 0, y: screen.minY - frame.minY, width: screen.width, height: screen.height)
    }

    /// Owners of the windows that show wallpapers, by window list name.
    static let wallpaperOwners: Set<String> = ["Dock", "WindowManager"]

    /// A thumbnail's frame on macOS 27, from what it reports and its bar's
    /// frame: its position is its center there (the bar's is its corner). A
    /// collapsed bar still reports thumbnails at full size, around its top edge,
    /// though it only shows a row of titles.
    static func thumbnailFrame(_ raw: CGRect, in bar: CGRect) -> CGRect {
        guard bar.height < raw.height else { return raw.offsetBy(dx: -raw.width / 2, dy: -raw.height / 2) }
        return CGRect(x: raw.minX - titleSize.width / 2, y: bar.maxY - titleSize.height - 8,
                      width: titleSize.width, height: titleSize.height)
    }
    private static let titleSize = CGSize(width: 72, height: 24)

    /// A bit more than the height of an expanded Spaces bar (202 or 220 pt,
    /// measured on macOS 27.3.1).
    static let barReach: CGFloat = 260

    /// The picture within a thumbnail on macOS 27. Its window and what
    /// accessibility reports also hold a margin around it and the title below.
    /// Measured on 27.3.1, for desktops and fullscreen Spaces: 160x90 in 190x129
    /// on a 16:9 display, 139x90 in 169x129 on a MacBook's.
    static func picture(in thumbnail: CGRect) -> CGRect {
        guard thumbnail.width > 2 * margin, thumbnail.height > margin + titleMargin else { return thumbnail }
        return CGRect(x: thumbnail.minX + margin, y: thumbnail.minY + margin,
                      width: thumbnail.width - 2 * margin, height: thumbnail.height - margin - titleMargin)
    }
    /// How high the picture is, on every display.
    static let pictureHeight: CGFloat = 90
    private static let margin: CGFloat = 15
    private static let titleMargin: CGFloat = 24
}
