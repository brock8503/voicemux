import XCTest
@testable import VoiceMux

final class AgentToolCardModelTests: XCTestCase {
    private func model(_ status: AgentToolStatus, summary: String = "pane: \"%3\"") -> AgentToolCardModel {
        AgentToolCardModel(AgentToolRecord(id: "c1", name: "read_pane", summary: summary, status: status))
    }

    func testStatusLabels() {
        let cases: [(AgentToolStatus, String, AgentToolCardModel.StatusRole)] = [
            (.running, "running…", .running),
            (.done, "done", .done),
            (.failed("boom"), "failed", .failed),
            (.awaitingApproval, "needs approval", .approval),
            (.denied, "denied", .denied),
        ]
        for (status, label, role) in cases {
            let m = model(status)
            XCTAssertEqual(m.statusLabel, label)
            XCTAssertEqual(m.statusRole, role)
        }
    }

    func testRunningOpenSessionSaysConnecting() {
        let record = AgentToolRecord(id: "c1", name: "open_session", summary: "server: \"mac\", session: \"logs\"", status: .running)
        XCTAssertEqual(AgentToolCardModel(record).statusLabel, "connecting")
        XCTAssertEqual(AgentToolCardModel(record).statusRole, .running)
        var done = record
        done.status = .done
        XCTAssertEqual(AgentToolCardModel(done).statusLabel, "done")
    }

    func testShortSummaryIsNotTruncated() {
        let m = model(.done, summary: "a\nb")
        XCTAssertEqual(m.title, "Read pane")
        XCTAssertEqual(m.summaryLines, ["a", "b"])
        XCTAssertFalse(m.isTruncated)
    }

    func testLongSummaryTruncates() {
        let m = model(.done, summary: "1\n2\n3\n4\n5")
        XCTAssertEqual(m.summaryLines, ["1", "2", "3"])
        XCTAssertTrue(m.isTruncated)
    }
}
