import XCTest

@MainActor
extension WideTerminalUITests {
    /// The log events after `mark`, read once a client size has reached tmux. A pinch's lift saves its size as a
    /// setting and only that save resizes tmux, so the send can come well after the drawn size has settled.
    func eventsOnceTheSizeIsSent(after mark: Int, timeout: TimeInterval = 15) throws -> [Event] {
        _ = try waitForEvent("clientSize.sent", timeout: timeout) { $0.number > mark }
        return try readEvents().filter { $0.number > mark }
    }
}
