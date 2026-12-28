import XCTest

extension XCTestCase {
    /// Waits for something to come true, however slow the machine is. The
    /// assertions after it tell what is wrong if it never does.
    @MainActor func until(atMost seconds: Double = 10, _ isSo: @escaping () -> Bool) async {
        let end = Date() + seconds
        while !isSo(), Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Gives what must not happen the time to happen.
    @MainActor func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
}
