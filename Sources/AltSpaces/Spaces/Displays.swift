import AppKit
import ApplicationServices
import IOKit

/// Display numbers and IDs, for any number of displays.
enum Displays {
    /// nil for an unknown one, and for "Main", which macOS says when all
    /// displays share their Spaces.
    static func id(of uuid: String) -> CGDirectDisplayID? {
        guard let id = CFUUIDCreateFromString(nil, uuid as CFString).map(CGDisplayGetDisplayIDFromUUID), id != 0 else { return nil }
        return id
    }

    /// The UUID macOS gives a display, as Spaces report it.
    static func uuid(of id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func uuid(of screen: NSScreen?) -> String? {
        guard let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return uuid(of: number.uint32Value)
    }

    /// Whether the screen is the display with this UUID.
    static func screen(_ screen: NSScreen?, is displayUUID: String) -> Bool {
        uuid(of: screen)?.caseInsensitiveCompare(displayUUID) == .orderedSame
    }

    /// In the order they are numbered: the main display, then the others from
    /// left to right. (macOS's own list may come in another order each time.)
    /// `area`: where a display is, global with the origin at the top left.
    static func numbered(_ uuids: [String], main: String, area: (String) -> CGRect?) -> [String] {
        let rest = uuids.filter { $0.caseInsensitiveCompare(main) != .orderedSame }
        let first = uuids.filter { $0.caseInsensitiveCompare(main) == .orderedSame }
        guard rest.count > 1 else { return first + rest }
        let placed = rest.enumerated().map { (index: $0, uuid: $1, area: area($1)) }
        return first + placed.sorted { a, b in
            guard let one = a.area, let two = b.area else { return a.area != nil ? true : b.area != nil ? false : a.index < b.index }
            return (one.minX, one.minY, a.index) < (two.minX, two.minY, b.index)
        }.map(\.uuid)
    }

    /// How many displays this Mac can drive, its own included: one for every
    /// display engine in the chip. (An M1 Pro has three: the built-in display's
    /// and two more.) 0 if it doesn't say.
    static let supported: Int = {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &services) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(services) }
        var count = 0
        while case let service = IOIteratorNext(services), service != 0 {
            count += 1
            IOObjectRelease(service)
        }
        return count
    }()

    /// The last display number to offer: what the Mac supports, or more if more
    /// are connected (some adapters add their own) or in use already.
    static func last(supported: Int, connected: Int, used: [Int]) -> Int {
        max(supported > 0 ? supported : 4, connected, used.max() ?? 1)
    }

    /// Mission Control keeps a part for each display; nil for anything else.
    static func id(ofMissionControlPart element: AXUIElement) -> CGDirectDisplayID? {
        var name: CFTypeRef?, value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXIdentifierAttribute as CFString, &name) == .success, name as? String == "mc.display",
              AXUIElementCopyAttributeValue(element, "AXDisplayID" as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.uint32Value
    }
}

/// Tells a change of the displays from the rest of what macOS calls a change of
/// screen parameters. It says so for every step of the brightness range too, as HDR
/// video comes and goes: some 25 times in 2 seconds (measured on 27.3.1).
struct DisplayLayout {
    struct Display: Equatable {
        let id: UInt32
        let frame: CGRect
        let scale: CGFloat
    }
    private var last: [Display]
    private var changed: TimeInterval?

    init(_ displays: [Display]) { last = displays }

    /// Whether displays came, went, moved or changed size: now, or in the last 2
    /// seconds. macOS may still be moving windows and Spaces around for that long.
    mutating func isChanging(to displays: [Display], at time: TimeInterval) -> Bool {
        if displays != last {
            last = displays
            changed = time
        }
        return changed.map { time - $0 < 2 } ?? false
    }

    @MainActor static var current: [Display] {
        NSScreen.screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return Display(id: number?.uint32Value ?? 0, frame: screen.frame, scale: screen.backingScaleFactor)
        }
    }
}
