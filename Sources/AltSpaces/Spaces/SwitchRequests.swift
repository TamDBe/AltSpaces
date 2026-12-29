import Foundation

/// One switch at a time (macOS 27). A switch on another display takes a while, as
/// it goes through Mission Control. A new one, to any Space, takes its place: the
/// old one stops and closes the Mission Control it opened, and only then the new
/// one starts. So it never finds that open, or closes one that isn't its own.
@MainActor
final class SwitchRequests {
    /// One request, as its own work sees it.
    @MainActor final class Request {
        fileprivate(set) var isCancelled = false
        /// The user is in Mission Control now, so it stays.
        fileprivate(set) var leavesMissionControl = false
    }
    typealias Work = @MainActor (Request) async -> Void

    private var last: (request: Request, task: Task<Void, Never>)?

    /// `body` runs at once, or as soon as the one before has cleaned up (then
    /// `isLate`). It returns the rest of its work, if that takes a while.
    func begin(_ body: @escaping @MainActor (_ isLate: Bool) -> Work?) {
        let request = Request(), before = last?.task
        last?.request.isCancelled = true
        last = nil
        var rest: Work?
        if before == nil {
            rest = body(false)
            guard rest != nil else { return }
        }
        let task = Task { @MainActor [rest] in
            await before?.value
            if let work = rest ?? (before == nil || request.isCancelled ? nil : body(true)) { await work(request) }
            if self.last?.request === request { self.last = nil }
        }
        last = (request, task)
    }

    /// The user took over, in Mission Control: it is left as it is.
    func handOver() {
        last?.request.leavesMissionControl = true
        last?.request.isCancelled = true
    }
}

/// Picks a Space in Mission Control: opens it if need be, presses the thumbnail,
/// and sees to it that Mission Control is closed again if it was opened here.
@MainActor
struct MissionControlPick {
    /// Whether Mission Control is there. It still is for a moment as it closes.
    var isOpen: () -> Bool
    /// Opens it, or closes it if it is open.
    var toggle: () -> Void
    /// Presses the Space's thumbnail. False if it isn't there yet.
    var press: () -> Bool
    /// Whether the Space is the current one now.
    var isThere: () -> Bool
    /// Seconds. Has to last even if the task is cancelled.
    var pause: (Double) async -> Void = { seconds in
        await withCheckedContinuation { done in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }

    /// Whether it went there.
    func run(for request: SwitchRequests.Request) async -> Bool {
        let opensIt = !isOpen()
        if opensIt { toggle() }
        var isPressed = false
        for _ in 0..<40 where !request.isCancelled {
            isPressed = press()
            if isPressed { break }
            await pause(0.05)
        }
        var arrived = false
        if isPressed {
            for _ in 0..<20 where !request.isCancelled && !arrived {
                await pause(0.1)
                arrived = isThere()
            }
        }
        if opensIt { await close(wasPressed: isPressed, for: request) }
        return arrived
    }

    /// Pressed, it closes by itself. Not pressed, it may still be about to open:
    /// asked to close by then, it would stay open.
    private func close(wasPressed: Bool, for request: SwitchRequests.Request) async {
        if wasPressed {
            if await waits(until: { !isOpen() }, atMost: 1) { return }
        } else if !(await waits(until: isOpen, atMost: 1)) {
            return
        }
        guard !request.leavesMissionControl else { return }
        toggle()
        _ = await waits(until: { !isOpen() }, atMost: 1)
    }

    private func waits(until isSo: () -> Bool, atMost seconds: Double) async -> Bool {
        for _ in 0..<Int(seconds / 0.05) {
            if isSo() { return true }
            await pause(0.05)
        }
        return isSo()
    }
}
