import XCTest
@testable import VoiceMux

/// What a call a check-in opened leaves behind: the agent's own ask on it is kept.
@MainActor
final class AgentCheckInAnswerTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start + seconds }

    /// Nobody answers a check-in's call, but on it the agent asks to come back in 5 min: standby waits that 5 min,
    /// with its reason, and the ask is used up, so the next check-in's call waits its 20 s for an answer, not 3.
    func testTheAgentsAskOnAnUnansweredCheckInCallIsKept() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.enterStandby(at: at(45))
        XCTAssertEqual(plan.checkInDue(at: at(165), changed: true), .reopen(number: 1, reason: nil))
        plan.wentLive(at: at(166), isCheckInCall: true)
        plan.noteRequest(AgentCheckInPlan.Request(after: 300, reason: "the build"))
        XCTAssertEqual(plan.standbyDue, at(169), "3 s after the agent's last word")

        plan.enterStandby(at: at(169))
        guard case .standby(let since, let next, _, _, let reason) = plan.state else { return XCTFail("\(plan.state)") }
        XCTAssertEqual(next, at(469), "the asked-for 5 min")
        XCTAssertEqual(reason, "the build")
        XCTAssertEqual(since, at(45), "the 2 h still counts from the first quiet")
        XCTAssertNil(plan.request, "the ask is used up")

        XCTAssertEqual(plan.checkInDue(at: at(469), changed: false), .reopen(number: 2, reason: "the build"))
        plan.wentLive(at: at(470), isCheckInCall: true)
        XCTAssertEqual(plan.standbyDue, at(490), "20 s for an answer")
    }
}
