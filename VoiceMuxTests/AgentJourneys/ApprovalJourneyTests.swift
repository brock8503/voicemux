import XCTest
@testable import VoiceMux

/// Fast twins of the agent UI tests about approvals and tool calls (AgentUITests, AgentE2ETests).
@MainActor
final class ApprovalJourneyTests: XCTestCase {
    /// AgentUITests.testDenyNeverRunsAndAgentIsTold: denying the close_window card runs nothing and tells the agent.
    func testDenyNeverRunsAndAgentIsTold() async throws {
        let journey = try await makeAgentJourney(script: "close-window-approval")
        await journey.openSession()
        await journey.launch()

        let request = try XCTUnwrap(
            journey.model.approvals.pending.first,
            "no approval card for close_window; t1: \(String(describing: journey.model.agent.toolRecord("t1")?.status))"
        )
        XCTAssertEqual(request.id, "t1")
        XCTAssertEqual(journey.model.agent.toolRecord("t1")?.status, .awaitingApproval)

        await journey.model.approvalCoordinator.deny(AgentApprovalCoordinator.Expected(request))

        let record = try XCTUnwrap(journey.model.agent.toolRecord("t1"))
        guard case .denied = record.status else { return XCTFail("t1 is \(record.status), not denied") }
        XCTAssertEqual(journey.transport?.sentToolResults, ["t1"])
        XCTAssertTrue(journey.model.approvals.pending.isEmpty)
    }
}
