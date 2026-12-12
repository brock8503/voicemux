import XCTest
@testable import VoiceMux

/// A reconnect that can't start, because its session is no longer open, goes back to the library and says why: in
/// the log at error level, and on screen in a toast.
@MainActor
final class RootModelReconnectFailureTests: XCTestCase {
    func testReconnectingASessionThatIsNotOpenLogsTheFailure() {
        let sink = TestLogSink()
        let harness = makeRootModelHarness(logger: sink.logger)

        harness.model.reconnectActiveSession(UUID(), source: .manualButton)

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(sink.contains("error", "reconnect", "reconnect.failed"), sink.lines.joined(separator: "\n"))
        let line = sink.lines("reconnect.failed").first ?? ""
        XCTAssertTrue(line.contains("source=\(TerminalReconnectSource.manualButton.traceLabel)"), line)
        XCTAssertTrue(line.contains("error_type=ReconnectError"), "the error isn't in the line: \(line)")
    }

    func testReconnectingASessionThatIsNotOpenSaysSoInAToast() {
        let harness = makeRootModelHarness(logger: TestLogSink().logger)
        defer { VoiceMuxToastQueue.shared.dismiss() }

        harness.model.reconnectActiveSession(UUID(), source: .manualButton)

        XCTAssertEqual(VoiceMuxToastQueue.shared.current?.message, "Couldn’t reconnect: the session was closed")
        XCTAssertEqual(VoiceMuxToastQueue.shared.current?.severity, .warning)
    }
}
