import XCTest
@testable import VoiceMux

/// The check-in rules with the clock passed in: standby after 45 s of quiet, check-ins at 2, 4, 8, 16, 30, 30 and
/// 30 min, the last at 2 h saying it's stopping, 20 s for an answer, and the agent's own first wait.
final class AgentCheckInPlanTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start + seconds }

    func testAQuietLiveConversationGoesToStandbyAfter45Seconds() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        XCTAssertEqual(plan.standbyDue, at(45))
        plan.noteActivity(at: at(30), byUser: true)
        XCTAssertEqual(plan.standbyDue, at(75), "a word starts the quiet over")
        plan.noteActivity(at: at(40), byUser: false)
        XCTAssertEqual(plan.standbyDue, at(85), "so does the agent's")
    }

    func testNothingGoesToStandbyWhileSomethingIsUnderWay() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.noteBusy(true, at: at(10))
        XCTAssertNil(plan.standbyDue, "a tool running or an approval up isn't quiet")
        plan.noteActivity(at: at(100), byUser: false)
        XCTAssertNil(plan.standbyDue)
        plan.noteBusy(false, at: at(200))
        XCTAssertEqual(plan.standbyDue, at(245))
    }

    /// With nothing changing, every check-in passes quietly until the last, at 2 h, which opens a call to say so.
    func testTheBackoffIs2481630303030MinutesAndGivesUpAt2Hours() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.enterStandby(at: at(45))
        var times: [TimeInterval] = []
        var outcomes: [AgentCheckInPlan.CheckIn] = []
        while case .standby(_, let next, _, _, _) = plan.state {
            times.append(next.timeIntervalSince(at(45)) / 60)
            XCTAssertNil(plan.checkInDue(at: next - 1, changed: false), "not before it's due")
            outcomes.append(plan.checkInDue(at: next, changed: false)!)
        }
        XCTAssertEqual(times, [2, 6, 14, 30, 60, 90, 120], "2, 4, 8, 16, 30, 30, 30 min apart")
        XCTAssertEqual(outcomes, (1...6).map { .passQuietly(number: $0) } + [.giveUp(number: 7)])
        XCTAssertEqual(plan.state, .off)
    }

    func testAChangeOnScreenReopensTheCallAndAnUnansweredOneCarriesOnTheBackoff() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.enterStandby(at: at(0))
        XCTAssertEqual(plan.checkInDue(at: at(120), changed: true), .reopen(number: 1, reason: nil))

        plan.wentLive(at: at(125), isCheckInCall: true)
        XCTAssertEqual(plan.standbyDue, at(145), "20 s for an answer")
        plan.noteActivity(at: at(130), byUser: false)
        XCTAssertEqual(plan.standbyDue, at(150), "the agent's check-in sentence doesn't count as an answer")
        plan.enterStandby(at: at(150))
        guard case .standby(let since, let next, _, let number, _) = plan.state else { return XCTFail("\(plan.state)") }
        XCTAssertEqual(since, at(0), "the 2 h still count from the first quiet")
        XCTAssertEqual(next, at(150 + 240), "then 4 min")
        XCTAssertEqual(number, 1)
    }

    func testTheUserAnsweringACheckInStartsTheBackoffOver() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.enterStandby(at: at(0))
        _ = plan.checkInDue(at: at(120), changed: true)
        plan.wentLive(at: at(125), isCheckInCall: true)
        plan.noteActivity(at: at(130), byUser: true)
        XCTAssertEqual(plan.standbyDue, at(175), "an ordinary conversation again: 45 s")

        plan.enterStandby(at: at(175))
        guard case .standby(let since, let next, _, let number, _) = plan.state else { return XCTFail("\(plan.state)") }
        XCTAssertEqual(since, at(175))
        XCTAssertEqual(next, at(175 + 120), "2 min again")
        XCTAssertEqual(number, 0)
    }

    /// The agent's own wait sets the first check-in, which reopens the call with its reason; the backoff goes on
    /// from that wait, and the last still lands on the 2 h.
    func testTheAgentsRequestSetsTheFirstCheckIn() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.noteRequest(.init(after: 3600, reason: "the build"))
        plan.noteActivity(at: at(10), byUser: false)
        XCTAssertEqual(plan.standbyDue, at(13), "standby once the agent has finished speaking")

        plan.enterStandby(at: at(13))
        XCTAssertNil(plan.request)
        XCTAssertEqual(plan.checkInDue(at: at(13 + 3600), changed: false), .reopen(number: 1, reason: "the build"))
        plan.wentLive(at: at(13 + 3605), isCheckInCall: true)
        plan.enterStandby(at: at(13 + 3625))
        XCTAssertEqual(plan.checkInDue(at: at(13 + 3625 + 1800), changed: false), .passQuietly(number: 2))
        guard case .standby(_, let next, _, _, _) = plan.state else { return XCTFail("\(plan.state)") }
        XCTAssertEqual(next, at(13 + 7200), "clamped to the 2 h")
        XCTAssertEqual(plan.checkInDue(at: next, changed: false), .giveUp(number: 3))
    }

    func testCancellingTheRequestAndStopping() {
        var plan = AgentCheckInPlan()
        plan.wentLive(at: at(0))
        plan.noteRequest(.init(after: 60, reason: "tests"))
        XCTAssertTrue(plan.cancelRequest())
        XCTAssertFalse(plan.cancelRequest())
        XCTAssertEqual(plan.standbyDue, at(45))

        plan.enterStandby(at: at(45))
        plan.stop()
        XCTAssertEqual(plan.state, .off)
        XCTAssertNil(plan.checkInDue(at: at(10_000), changed: true))
    }

    func testTheWaitDoublesUpToHalfAnHour() {
        XCTAssertEqual(AgentCheckInPlan.nextWait(after: 120), 240)
        XCTAssertEqual(AgentCheckInPlan.nextWait(after: 960), 1800)
        XCTAssertEqual(AgentCheckInPlan.nextWait(after: 3600), 1800)
    }
}
