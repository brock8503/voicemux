import Foundation
import XCTest

extension XCTestCase {
    /// Ends the test process if the running test is still going `limit` seconds from now, naming the test and what
    /// most likely blocked it. Tests that make the system's synchronous calls (a pasteboard's or the keychain's XPC,
    /// GhosttyKit's surface calls) can wait on them forever, where no expectation's timeout can fire, and the runs
    /// don't turn XCTest's own time limits on (the xctestrun carries TestTimeoutsEnabled 0): one call that never
    /// returns would stall the whole suite. Ending the process fails the test as crashed, its crash report shows the
    /// blocked thread's stack, and the runner restarts for the tests after it. The watchdog stands down once the
    /// test's body is done, as its teardown blocks run; call this from `setUp` or at the start of a test.
    func armHangWatchdog(limit: TimeInterval, blocker: String) {
        let test = name
        let watchdog = DispatchWorkItem {
            fatalError("\(test) still running after \(Int(limit)) s: \(blocker) blocked it")
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: watchdog)
        addTeardownBlock { watchdog.cancel() }
    }
}
