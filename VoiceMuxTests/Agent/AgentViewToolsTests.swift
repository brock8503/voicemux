import XCTest
@testable import VoiceMux

/// `set_agent_view` and `end_conversation`: their arguments, when the goodbye is over, and the session answering
/// them on the UI tests' script.
@MainActor
final class AgentViewToolsTests: XCTestCase {
    private func arguments(_ json: String) -> Data { Data(json.utf8) }

    func testViewNamesPillOrHalf() throws {
        XCTAssertEqual(try AgentViewTools.view(from: arguments(#"{"view":"pill"}"#)), .pill)
        XCTAssertEqual(try AgentViewTools.view(from: arguments(#"{"view":"Half"}"#)), .half)
        XCTAssertEqual(AgentViewTools.View.pill.presentation, .docked)
        XCTAssertEqual(AgentViewTools.View.half.presentation, .expanded)
    }

    func testViewRefusesAnythingElse() {
        XCTAssertThrowsError(try AgentViewTools.view(from: arguments(#"{"view":"full"}"#)))
        XCTAssertThrowsError(try AgentViewTools.view(from: arguments("{}")))
        XCTAssertThrowsError(try AgentViewTools.view(from: arguments(#"{"view":3}"#)))
    }

    /// It waits for a goodbye to start, then for it to end, and never past the limit.
    func testEndsOnceTheGoodbyeIsOver() {
        let soon = Duration.milliseconds(100)
        XCTAssertFalse(AgentViewTools.shouldEnd(elapsed: soon, activity: .listening, hasSpoken: false))
        XCTAssertFalse(AgentViewTools.shouldEnd(elapsed: soon, activity: .thinking, hasSpoken: false))
        XCTAssertFalse(AgentViewTools.shouldEnd(elapsed: .seconds(2), activity: .speaking, hasSpoken: true))
        XCTAssertTrue(AgentViewTools.shouldEnd(elapsed: soon, activity: .listening, hasSpoken: true))
        let start = AgentViewTools.goodbyeStart, limit = AgentViewTools.goodbyeLimit
        XCTAssertTrue(AgentViewTools.shouldEnd(elapsed: start, activity: .listening, hasSpoken: false))
        XCTAssertTrue(AgentViewTools.shouldEnd(elapsed: limit, activity: .speaking, hasSpoken: true))
    }

    func testCatalogListsBothTools() {
        let names = VoiceMuxToolCatalog.all(fullControl: false).map(\.name)
        XCTAssertTrue(names.contains(AgentViewTools.setViewName))
        XCTAssertTrue(names.contains(AgentViewTools.endName))
    }

    /// The retired UI test's script, in-process (AgentViewToolsUITests.testTheAgentMovesItselfThenEnds): the agent
    /// opens the half drawer, goes to the pill, then ends the conversation only after its goodbye is spoken.
    func testTheAgentMovesItselfThenEnds() async throws {
        let journey = try await makeAgentJourney(script: "view-tools-on-start")
        await journey.openSession()
        Task { await journey.launch(presentation: .docked) }
        let agent = journey.model.agent

        let half = await journey.waitUntil(timeout: .seconds(10)) { agent.presentation == .expanded }
        XCTAssertTrue(half, "presentation: \(agent.presentation)")
        XCTAssertEqual(journey.toolStatus("view-half"), "done")

        let pill = await journey.waitUntil(timeout: .seconds(10)) { agent.presentation == .docked }
        XCTAssertTrue(pill, "presentation: \(agent.presentation)")

        let speaking = await journey.waitUntil(timeout: .seconds(10)) { agent.activity == .speaking }
        XCTAssertTrue(speaking)
        XCTAssertEqual(agent.phase, .live, "it ended while the goodbye was still being spoken")

        let ended = await journey.waitUntil(timeout: .seconds(5)) { journey.transport?.log.contains("end") == true }
        XCTAssertTrue(ended, "log: \(journey.transport?.log ?? [])")
        XCTAssertEqual(agent.phase, .ended(reason: nil))
        XCTAssertEqual(journey.dock.line, "Conversation ended")
    }

    /// A conversation the user already ended isn't ended again, and a new one isn't ended by the old call.
    func testAnEndCallLeavesALaterConversationAlone() async throws {
        let journey = try await makeAgentJourney(script: "live-on-start")
        await journey.openSession()
        await journey.launch()
        let agent = journey.model.agent
        _ = agent.endAfterGoodbye()
        await agent.end()
        await journey.launch()
        try await Task.sleep(for: AgentViewTools.goodbyeLimit + .milliseconds(500))
        XCTAssertEqual(agent.phase, .live)
    }
}
