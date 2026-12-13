import ElevenLabs
import XCTest
@testable import VoiceMux

/// A conversation the SDK fails (refused credentials, a quota or rate limit the server reports, a connection that
/// broke) logs its error at error level, by case and code only: the phase line alone carried the SDK's words.
@MainActor
final class ElevenLabsConversationErrorLogTests: XCTestCase {
    override func setUp() {
        super.setUp()
        VoiceMuxLogger.shared.store.clear()
    }

    private func logLines() -> [String] {
        let store = VoiceMuxLogger.shared.store
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
    }

    func testAFailedConversationLogsItsErrorCaseWithoutItsMessage() {
        ElevenLabsAgentTransport.logFailure(of: .error(.authenticationFailed("key sk_live_123 was revoked")))

        let lines = logLines().filter { $0.contains("conversation.failed") }
        XCTAssertEqual(lines.count, 1, "\(logLines().suffix(5))")
        XCTAssertTrue(lines.first?.contains("error_case=authenticationFailed") == true, "\(lines)")
        XCTAssertFalse(logLines().joined().contains("sk_live_123"), "the SDK's message was logged")
    }

    func testOtherStatesLogNothing() {
        ElevenLabsAgentTransport.logFailure(of: .ended(reason: .userEnded))
        ElevenLabsAgentTransport.logFailure(of: .idle)
        XCTAssertTrue(logLines().filter { $0.contains("conversation.failed") }.isEmpty)
    }
}
