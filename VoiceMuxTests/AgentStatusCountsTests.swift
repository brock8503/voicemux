@testable import VoiceMux
import XCTest

/// The island's counts: agents at work and agents waiting for a response, with idle panes left out, drawn in the
/// same colours as the navigation menu's dots.
final class AgentStatusCountsTests: XCTestCase {
    func testCountsIgnoreIdle() {
        let counts = AgentStatusCounts(states: [.working, .idle, .needsAttention, .working])

        XCTAssertEqual(counts.working, 2)
        XCTAssertEqual(counts.waiting, 1)
    }

    func testEmptyIsZero() {
        XCTAssertEqual(AgentStatusCounts(states: []), .zero)
    }

    /// The menu's dots and the island both draw `color`; the menu keeps no mapping of its own.
    func testDotColoursMatchTheTmuxNavigator() {
        XCTAssertEqual(TerminalPaneAgentState.working.color, .green)
        XCTAssertEqual(TerminalPaneAgentState.needsAttention.color, .orange)
        XCTAssertEqual(TerminalPaneAgentState.idle.color, .gray)
    }

    func testContentStateRoundTripsThroughJSON() throws {
        let counts = AgentStatusCounts(working: 3, waiting: 1)
        let state = AgentStatusAttributes.ContentState(counts: counts, isCurrent: false)

        let decoded = try JSONDecoder().decode(
            AgentStatusAttributes.ContentState.self, from: JSONEncoder().encode(state)
        )

        XCTAssertEqual(decoded, state)
    }
}
