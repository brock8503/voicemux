import XCTest
@testable import VoiceMux

/// The dock says a message went unanswered instead of "Thinking…" for good.
final class AgentDockUnansweredTests: XCTestCase {
    func testAnUnansweredMessageReplacesThinking() {
        let transcript: [AgentTranscriptItem] = [.user(id: "u1", text: "status?")]
        let thinking = AgentDockSummary.make(phase: .live, activity: .thinking, transcript: transcript)
        XCTAssertEqual(thinking.line, "Thinking…")

        let unanswered = AgentDockSummary.make(
            phase: .live, activity: .thinking, transcript: transcript, isUnanswered: true
        )
        XCTAssertEqual(unanswered.line, AgentDockSummary.unansweredLine)
        XCTAssertNil(unanswered.caption)
    }
}
