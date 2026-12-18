import AppKit
import SwiftUI
import os

/// Keeps a click or a key from closing Mission Control while AltSpaces adds or
/// closes Spaces in it, and says what is going on.
///
/// While it is up, mouse buttons, scrolling, keys and trackpad gestures are
/// swallowed; the pointer still moves. Esc cancels. Input always comes back
/// after `timeout`, even if the work is still going.
@MainActor
final class MissionControlGuard {
    static let timeout: Duration = .seconds(5)
    private static let escape: Int64 = 53
    private static let log = Logger(subsystem: "app.altspaces.AltSpaces", category: "guard")

    /// True once the user pressed Esc.
    private(set) var isCancelled = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var panel: NSPanel?

    /// Puts the guard up and shows `message`. Call `end()` on every way out.
    func begin(_ message: String) {
        isCancelled = false
        showPanel(message)
        installTap()
        timer = Timer.scheduledTimer(withTimeInterval: Double(Self.timeout.components.seconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                Self.log.notice("guard timed out, input is back")
                self?.removeTap()
            }
        }
    }

    func end() {
        timer?.invalidate()
        timer = nil
        removeTap()
        panel?.orderOut(nil)
        panel = nil
    }

    // MARK: Input

    private func installTap() {
        guard tap == nil else { return }
        var types: [UInt32] = [
            CGEventType.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel, .keyDown, .keyUp,
        ].map(\.rawValue)
        types += [18, 19, 20, 29, 30, 31, 32] // trackpad: rotate, begin/end gesture, gesture, magnify, swipe, smart magnify
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MissionControlGuard>.fromOpaque(refcon).takeUnretainedValue()
            let swallow = MainActor.assumeIsolated { me.handle(type: type, event: event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else {
            Self.log.error("input guard unavailable")
            return
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    /// Returns true to swallow the event.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == Self.escape, !isCancelled {
            Self.log.notice("cancelled with Esc")
            isCancelled = true
            removeTap() // input is the user's again; the work stops at its next step
        }
        return true
    }

    // MARK: Message

    private func showPanel(_ message: String) {
        guard let screen = NSScreen.screens.first else { return }
        let host = NSHostingView(rootView: MissionControlGuardView(message: message))
        let size = host.fittingSize
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 24,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver // over Mission Control
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct MissionControlGuardView: View {
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(message).font(.system(size: 13, weight: .semibold))
            Text("Esc to cancel").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .fixedSize()
    }
}
