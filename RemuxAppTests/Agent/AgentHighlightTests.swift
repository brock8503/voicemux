import XCTest
@testable import Remux

@MainActor final class AgentHighlightTests: XCTestCase {
    private static let work = AgentApprovalScope(server: "mac-mini", session: "work")

    private func request(_ id: String, target: AgentApprovalTarget?, scope: AgentApprovalScope? = work) -> AgentApprovalRequest {
        AgentApprovalRequest(
            id: id, toolName: "run_command", title: "Run command", detail: "make", target: target, scope: scope,
            isMCP: false, call: AgentToolCall(id: id, name: "run_command", arguments: Data("{}".utf8), expectsResponse: true)
        )
    }

    func testTheHighlightFollowsTheFirstWaitingRequest() {
        let pending = [request("t1", target: .pane("%3")), request("t2", target: .window("@2"))]
        XCTAssertEqual(
            AgentHighlight.approvals(pending: pending, highlightTarget: .pane("%3"), shownScope: Self.work),
            [AgentHighlight(id: "t1", target: .pane("%3"), style: .approval, label: "needs approval")]
        )
    }

    func testNoHighlightWithoutATarget() {
        XCTAssertEqual(AgentHighlight.approvals(pending: [], highlightTarget: nil, shownScope: Self.work), [])
        XCTAssertEqual(
            AgentHighlight.approvals(pending: [request("t1", target: nil)], highlightTarget: nil, shownScope: Self.work),
            []
        )
    }

    func testNoHighlightInAnotherSession() {
        let pending = [request("t1", target: .pane("%3"))]
        let other = AgentApprovalScope(server: "mac-mini", session: "logs")
        XCTAssertEqual(AgentHighlight.approvals(pending: pending, highlightTarget: .pane("%3"), shownScope: other), [])
        XCTAssertEqual(AgentHighlight.approvals(pending: pending, highlightTarget: .pane("%3"), shownScope: nil), [])
    }

    func testAnUnscopedRequestHighlightsWhereverItsTargetIs() {
        let pending = [request("t1", target: .pane("%3"), scope: nil)]
        XCTAssertEqual(
            AgentHighlight.approvals(pending: pending, highlightTarget: .pane("%3"), shownScope: Self.work).map(\.id),
            ["t1"]
        )
    }
}
