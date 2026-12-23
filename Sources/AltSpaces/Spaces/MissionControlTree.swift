import AppKit
import ApplicationServices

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
        NSRunningApplication.runningApplications(
            withBundleIdentifier: isInWindowManager ? "com.apple.WindowManager" : "com.apple.dock").first
    }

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
}
