import Foundation
import CoreGraphics
import QuartzCore
import os

/// Thin, defensive bindings to the private SkyLight (CGS/SLS) window-server API.
///
/// Symbols are resolved at runtime with `dlsym`, so a missing or renamed symbol
/// in a future macOS release degrades a feature instead of crashing at launch.
/// Every call here works with SIP enabled on macOS 14, 15 and 26, with one
/// exception noted on `setCurrentSpace`.
///
/// Deliberately NOT bound: `SLSMoveWindowsToManagedSpace`, `SLSAddWindowsToSpaces`,
/// `SLSRemoveWindowsFromSpaces`. With SIP on (macOS 15+) they return success and
/// do nothing.
enum SkyLight {
    typealias ConnectionID = Int32
    typealias SpaceID = UInt64

    private static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY
    )

    private static func symbol<T>(_ name: String, as _: T.Type) -> T? {
        guard let handle, let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    // MARK: - Function pointer types

    private typealias MainConnectionFn = @convention(c) () -> ConnectionID
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (ConnectionID) -> Unmanaged<CFArray>?
    private typealias GetCurrentSpaceFn = @convention(c) (ConnectionID, CFString) -> SpaceID
    private typealias SetCurrentSpaceFn = @convention(c) (ConnectionID, CFString, SpaceID) -> Void
    private typealias CopySpacesForWindowsFn = @convention(c) (ConnectionID, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let mainConnectionFn = symbol("SLSMainConnectionID", as: MainConnectionFn.self)
    private static let copyManagedDisplaySpacesFn = symbol("SLSCopyManagedDisplaySpaces", as: CopyManagedDisplaySpacesFn.self)
    private static let getCurrentSpaceFn = symbol("SLSManagedDisplayGetCurrentSpace", as: GetCurrentSpaceFn.self)
    private static let setCurrentSpaceFn = symbol("SLSManagedDisplaySetCurrentSpace", as: SetCurrentSpaceFn.self)
    private static let copySpacesForWindowsFn = symbol("SLSCopySpacesForWindows", as: CopySpacesForWindowsFn.self)
    private typealias MoveWindowsFn = @convention(c) (ConnectionID, CFArray, SpaceID) -> Void
    private static let moveWindowsFn = symbol("SLSMoveWindowsToManagedSpace", as: MoveWindowsFn.self)

    /// True when the read-only calls AltSpaces depends on are present.
    static var isAvailable: Bool {
        mainConnectionFn != nil && copyManagedDisplaySpacesFn != nil
    }

    static var connection: ConnectionID { mainConnectionFn?() ?? 0 }

    // MARK: - Events

    private typealias NotifyProc = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, ConnectionID) -> Void
    private typealias RegisterNotifyFn = @convention(c) (ConnectionID, NotifyProc, UInt32, UnsafeMutableRawPointer?) -> Int32
    private static let registerNotifyFn = symbol("SLSRegisterConnectionNotifyProc", as: RegisterNotifyFn.self)
    @MainActor private static var spaceCreated: ((CFTimeInterval) -> Void)?

    /// Calls `handler` with the time whenever the window server makes a Space of
    /// any kind, Mission Control's own included.
    @MainActor static func onSpaceCreated(_ handler: @escaping (CFTimeInterval) -> Void) {
        let first = spaceCreated == nil
        spaceCreated = handler
        guard first, let registerNotifyFn else { return }
        _ = registerNotifyFn(connection, { _, _, _, _, _ in
            let time = CACurrentMediaTime()
            DispatchQueue.main.async { MainActor.assumeIsolated { SkyLight.spaceCreated?(time) } }
        }, 1327, nil)
    }

    @MainActor private static var desktopEvent: ((SpaceID, Bool) -> Void)?
    private static let desktopProc: NotifyProc = { event, data, length, _, _ in
        guard let data, length >= 8 else { return }
        let id = data.loadUnaligned(as: UInt64.self), isNew = event == 1327
        // Mission Control's own Spaces are of other types.
        if isNew, spaceTypeFn?(connection, id) != 0 { return }
        let tell: @Sendable () -> Void = { MainActor.assumeIsolated { SkyLight.desktopEvent?(id, isNew) } }
        if Thread.isMainThread { tell() } else { DispatchQueue.main.async(execute: tell) }
    }
    private typealias SpaceTypeFn = @convention(c) (ConnectionID, SpaceID) -> Int32
    private static let spaceTypeFn = symbol("SLSSpaceGetType", as: SpaceTypeFn.self)

    /// Calls `handler` the moment a desktop was added (true) or any Space was
    /// removed (false): before Mission Control shows it.
    @MainActor static func onDesktopEvent(_ handler: @escaping (SpaceID, Bool) -> Void) {
        let first = desktopEvent == nil
        desktopEvent = handler
        guard first, let registerNotifyFn else { return }
        _ = registerNotifyFn(connection, desktopProc, 1327, nil)
        _ = registerNotifyFn(connection, desktopProc, 1328, nil)
    }

    @MainActor private static var windowCreated: (() -> Void)?

    /// Calls `handler` after any app made windows, once for a bunch of them.
    @MainActor static func onWindowCreated(_ handler: @escaping () -> Void) {
        let first = windowCreated == nil
        windowCreated = handler
        guard first, let registerNotifyFn else { return }
        _ = registerNotifyFn(connection, { _, _, _, _, _ in
            guard !SkyLight.windowsPending.withLock({ pending in defer { pending = true }; return pending }) else { return }
            DispatchQueue.main.async {
                SkyLight.windowsPending.withLock { $0 = false }
                MainActor.assumeIsolated { SkyLight.windowCreated?() }
            }
        }, 1325, nil)
    }
    private static let windowsPending = OSAllocatedUnfairLock(initialState: false)

    // MARK: - The pointer

    private typealias SetConnectionPropertyFn = @convention(c) (ConnectionID, ConnectionID, CFString, CFTypeRef) -> Int32
    private static let setConnectionPropertyFn = symbol("SLSSetConnectionProperty", as: SetConnectionPropertyFn.self)

    /// Hides the pointer, as only the app in front may otherwise. False if that
    /// isn't possible. Every success needs a `showPointer`.
    static func hidePointer() -> Bool {
        guard let setConnectionPropertyFn,
              setConnectionPropertyFn(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0 else { return false }
        return CGDisplayHideCursor(CGMainDisplayID()) == .success
    }

    static func showPointer() {
        CGDisplayShowCursor(CGMainDisplayID())
        _ = setConnectionPropertyFn?(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanFalse)
    }

    // MARK: - Reads

    /// Raw `SLSCopyManagedDisplaySpaces` output: one dictionary per display with
    /// keys "Display Identifier", "Current Space" and "Spaces".
    static func managedDisplaySpaces() -> [[String: Any]] {
        guard let fn = copyManagedDisplaySpacesFn,
              let array = fn(connection)?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        return array
    }

    static func currentSpace(displayUUID: String) -> SpaceID? {
        guard let fn = getCurrentSpaceFn else { return nil }
        let id = fn(connection, displayUUID as CFString)
        return id == 0 ? nil : id
    }

    private typealias WindowFrameFn = @convention(c) (ConnectionID, CGWindowID, UnsafeMutablePointer<CGRect>) -> Int32
    private static let windowFrameFn = symbol("SLSGetScreenRectForWindow", as: WindowFrameFn.self)

    /// Where a window is, from the top left. The quickest there is to ask.
    static func frame(ofWindow id: CGWindowID) -> CGRect? {
        var frame = CGRect.zero
        guard let windowFrameFn, windowFrameFn(connection, id, &frame) == 0 else { return nil }
        return frame
    }

    private typealias DisplayForSpaceFn = @convention(c) (ConnectionID, SpaceID) -> Unmanaged<CFString>?
    private static let displayForSpaceFn = symbol("SLSCopyManagedDisplayForSpace", as: DisplayForSpaceFn.self)

    /// The UUID of the display a Space is on, sooner than managedDisplaySpaces tells.
    static func display(ofSpace id: SpaceID) -> String? {
        displayForSpaceFn?(connection, id)?.takeRetainedValue() as String?
    }

    /// Spaces a set of windows belong to. Mask 0x7 = all spaces (current, other, user).
    static func spaces(forWindows windowIDs: [CGWindowID]) -> [SpaceID] {
        guard let fn = copySpacesForWindowsFn, !windowIDs.isEmpty else { return [] }
        let ids = windowIDs.map { NSNumber(value: $0) } as CFArray
        guard let result = fn(connection, 0x7, ids)?.takeRetainedValue() as? [NSNumber] else { return [] }
        return result.map { $0.uint64Value }
    }

    // MARK: - Writes

    /// Moves AltSpaces' own window to a Space without visiting it. (Checked on
    /// macOS 26: works for windows of our own connection.)
    @discardableResult
    static func moveWindow(_ windowID: CGWindowID, toSpace space: SpaceID) -> Bool {
        guard let fn = moveWindowsFn else { return false }
        fn(connection, [NSNumber(value: windowID)] as CFArray, space)
        return spaces(forWindows: [windowID]) == [space]
    }

    /// Moves several of AltSpaces' own windows to a Space at once, unchecked.
    static func moveWindows(_ windowIDs: [CGWindowID], toSpace space: SpaceID) {
        moveWindowsFn?(connection, windowIDs.map { NSNumber(value: $0) } as CFArray, space)
    }

    private typealias SetTransformFn = @convention(c) (ConnectionID, CGWindowID, CGAffineTransform) -> Int32
    private static let setTransformFn = symbol("SLSSetWindowTransform", as: SetTransformFn.self)
    private typealias SetTagsFn = @convention(c) (ConnectionID, CGWindowID, UnsafeMutablePointer<UInt64>, Int32) -> Int32
    private static let setTagsFn = symbol("SLSSetWindowTags", as: SetTagsFn.self)

    /// Shows AltSpaces' own window elsewhere than where it is. macOS 27 draws the
    /// thumbnails in Mission Control from where windows are, so one shown far
    /// away is in its Space's thumbnail and nowhere else.
    @discardableResult
    static func setTransform(_ transform: CGAffineTransform, ofWindow id: CGWindowID) -> Bool {
        setTransformFn?(connection, id, transform) == 0
    }

    private typealias TransactionCreateFn = @convention(c) (ConnectionID) -> Unmanaged<CFTypeRef>?
    private typealias TransactionTransformFn = @convention(c) (CFTypeRef, CGWindowID, Int32, Int32, CGAffineTransform) -> Int32
    private typealias TransactionCommitFn = @convention(c) (CFTypeRef, Int32) -> Int32
    private static let transactionCreateFn = symbol("SLSTransactionCreate", as: TransactionCreateFn.self)
    private static let transactionTransformFn = symbol("SLSTransactionSetWindowTransform", as: TransactionTransformFn.self)
    private static let transactionCommitFn = symbol("SLSTransactionCommit", as: TransactionCommitFn.self)

    /// The same for several windows, all in one frame if possible.
    static func setTransforms(_ transforms: [(CGWindowID, CGAffineTransform)]) {
        guard let transactionTransformFn, let transactionCommitFn,
              let transaction = transactionCreateFn?(connection)?.takeRetainedValue() else {
            for (id, transform) in transforms { setTransform(transform, ofWindow: id) }
            return
        }
        for (id, transform) in transforms { _ = transactionTransformFn(transaction, id, 0, 0, transform) }
        _ = transactionCommitFn(transaction, 0)
    }

    /// AltSpaces' own window goes when its Space is closed. (Others are moved to
    /// the display's first desktop.)
    static func bindToSpace(_ id: CGWindowID) {
        var tag: UInt64 = 1 << 48
        _ = setTagsFn?(connection, id, &tag, 64)
    }

    /// A Space of the window server's own that is never shown.
    private static let hiddenSpace: SpaceID = {
        guard addWindowsFn != nil,
              let create = symbol("SLSSpaceCreate", as: SpaceCreateFn.self),
              let setLevel = symbol("SLSSpaceSetAbsoluteLevel", as: SpaceLevelFn.self) else { return 0 }
        let id = create(connection, 1, nil)
        if id != 0 { _ = setLevel(connection, id, -1) }
        return id
    }()

    /// Takes AltSpaces' own windows off all desktops, out of sight.
    @discardableResult
    static func hideWindows(_ windowIDs: [CGWindowID]) -> Bool {
        guard hiddenSpace != 0, let addWindowsFn else { return false }
        return addWindowsFn(connection, hiddenSpace, windowIDs.map { NSNumber(value: $0) } as CFArray, 0x7) == 0
    }

    private typealias SpaceCreateFn = @convention(c) (ConnectionID, Int32, CFDictionary?) -> SpaceID
    private typealias SpaceLevelFn = @convention(c) (ConnectionID, SpaceID, Int32) -> Int32
    private typealias ShowSpacesFn = @convention(c) (ConnectionID, CFArray) -> Int32
    private typealias AddWindowsFn = @convention(c) (ConnectionID, SpaceID, CFArray, Int32) -> Int32
    private static let addWindowsFn = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindowsFn.self)

    /// A layer of the window server's own above all desktops: not a desktop,
    /// not in Mission Control, gone when AltSpaces quits. 0 if unavailable.
    private static let overlaySpace: SpaceID = {
        guard addWindowsFn != nil,
              let create = symbol("SLSSpaceCreate", as: SpaceCreateFn.self),
              let setLevel = symbol("SLSSpaceSetAbsoluteLevel", as: SpaceLevelFn.self),
              let show = symbol("SLSShowSpaces", as: ShowSpacesFn.self) else { return 0 }
        let id = create(connection, 1, nil)
        guard id != 0 else { return 0 }
        _ = setLevel(connection, id, 1)
        _ = show(connection, [NSNumber(value: id)] as CFArray)
        return id
    }()

    /// Takes AltSpaces' own window off the desktops and puts it on a layer that
    /// stays put while desktops change. (A window that joins all Spaces is taken
    /// off and put back on as you switch, which makes it blink.)
    @discardableResult
    static func moveToOverlaySpace(_ windowID: CGWindowID) -> Bool {
        guard overlaySpace != 0, let fn = addWindowsFn else { return false }
        _ = fn(connection, overlaySpace, [NSNumber(value: windowID)] as CFArray, 0x7)
        // On no desktop any more (the layer itself isn't listed).
        return spaces(forWindows: [windowID]).allSatisfy { $0 == overlaySpace }
    }

    /// Switches a display to a Space. Experimental: works with SIP on, but on
    /// macOS 15+ the Dock does not repaint and `activeSpaceDidChange` does not
    /// fire, so callers should treat the result as best-effort.
    @discardableResult
    static func setCurrentSpace(displayUUID: String, space: SpaceID) -> Bool {
        guard let fn = setCurrentSpaceFn else { return false }
        fn(connection, displayUUID as CFString, space)
        return true
    }
}
