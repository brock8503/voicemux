import XCTest
@testable import VoiceMux

/// A run of failed sends logs once, and a send that works again starts a new run, so the stream's failures never
/// flood the log they would be sent from.
@MainActor
final class TmuxDebugChannelSendFailureLogTests: XCTestCase {
    func testOneSendFailedLogPerRunOfFailures() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()
        harness.log("kept")
        await harness.sftpClient.failNextAppends(3)

        for _ in 0..<3 { await harness.channel.flush() }
        XCTAssertEqual(harness.sendFailureLogs, 1, "three failures in a row log once")

        await harness.channel.flush()
        let text = await harness.text("app.log")
        XCTAssertEqual(text, "kept\n")

        harness.log("again")
        await harness.sftpClient.failNextAppends(2)
        for _ in 0..<2 { await harness.channel.flush() }
        XCTAssertEqual(harness.sendFailureLogs, 2, "a new run after a send that worked logs once more")
    }
}
