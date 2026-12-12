import XCTest
@testable import VoiceMux

/// What the on-device model is asked when it summarizes history.
final class AgentHistorySummarizerTests: XCTestCase {
    private let sections = [
        "## Goal", "## Preferences", "## Progress", "### Done", "### In Progress", "### Blocked", "## Key Decisions",
        "## Next Steps", "## Critical Context"
    ]

    func testTheFirstChunkAsksForANewSummaryOfARecord() {
        let prompt = AgentHistorySummarizers.prompt(previousSummary: nil, conversation: "[User]: deploy the api")
        XCTAssertTrue(prompt.hasPrefix("<conversation>\n[User]: deploy the api\n</conversation>"), prompt)
        XCTAssertTrue(prompt.contains("Summarize this record."), prompt)
        XCTAssertFalse(prompt.contains("<previous-summary>"), prompt)
        for section in sections { XCTAssertTrue(prompt.contains(section), section) }
    }

    func testALaterChunkUpdatesThePreviousSummary() {
        let prompt = AgentHistorySummarizers.prompt(previousSummary: "## Goal\nShip it", conversation: "[Agent]: Done.")
        XCTAssertTrue(prompt.hasPrefix("<previous-summary>\n## Goal\nShip it\n</previous-summary>"), prompt)
        XCTAssertTrue(prompt.contains("<conversation>\n[Agent]: Done.\n</conversation>"), prompt)
        XCTAssertTrue(prompt.contains("Update the previous summary with the new record."), prompt)
        for section in sections { XCTAssertTrue(prompt.contains(section), section) }
    }

    func testTheModelIsToldItIsSummarizingNotConversing() {
        XCTAssertTrue(AgentHistorySummarizers.instructions.contains("never answer or continue it"))
    }

}
