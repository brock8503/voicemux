import Foundation
import XCTest
@testable import VoiceMux

/// The words for each problem, in each place that says it.
final class BackendProblemTests: XCTestCase {

    func testNothingThatCanRunAtThePathSet() {
        let problem = BackendProblem(.notFound, path: "/opt/tools/tmux")
        XCTAssertEqual(problem, .notAtPath("/opt/tools/tmux"))
        XCTAssertEqual(problem.sessionRowLine(for: .tmux), "Can't run tmux · Check path")
        XCTAssertEqual(problem.pathNote(for: .tmux), "VoiceMux can't run tmux from this path.")
        XCTAssertEqual(
            problem.message(for: .tmux),
            "VoiceMux can't run tmux from /opt/tools/tmux. Check the path in Edit Server."
        )
        XCTAssertTrue(problem.isFixedByPath)
    }

    func testAProgramTheServerCannotStart() {
        let message = "sh: 1: exec: /opt/tools/tmux: Exec format error"
        let atPath = BackendProblem(.couldNotStart(message), path: "/opt/tools/tmux")
        XCTAssertEqual(atPath.sessionRowLine(for: .tmux), "Running tmux failed · Check path")
        XCTAssertEqual(atPath.pathNote(for: .tmux), "Running it failed:")
        XCTAssertEqual(atPath.detail, message)
        XCTAssertEqual(atPath.message(for: .tmux), "Running /opt/tools/tmux failed.")
        XCTAssertEqual(BackendProblem(.couldNotStart(message), path: nil).message(for: .tmux), "Running tmux failed.")
        XCTAssertTrue(atPath.isFixedByPath)
    }

    /// The program ran and reported an error: its path isn't the cause, so there is no "Check path".
    func testAProgramThatRanAndFailed() {
        let problem = BackendProblem(.failed("protocol version mismatch (client 8, server 7)"), path: nil)
        XCTAssertEqual(problem.sessionRowLine(for: .tmux), "Running tmux failed")
        XCTAssertEqual(problem.pathNote(for: .tmux), "Running it failed:")
        XCTAssertEqual(problem.message(for: .tmux), "Running tmux failed.")
        XCTAssertEqual(problem.detail, "protocol version mismatch (client 8, server 7)")
        XCTAssertFalse(problem.isFixedByPath)

        let silent = BackendProblem(.failed(""), path: nil)
        XCTAssertNil(silent.detail)
        XCTAssertEqual(silent.pathNote(for: .tmux), "Running it failed.")
    }

    /// Ubuntu 20.04's tmux, as it reports its version.
    func testAnOldTmux() {
        let reason = BackendProblem.unsupportedVersion("3.0a").disconnectReason(for: .tmux)
        XCTAssertEqual(reason, TerminalDisconnectReason(
            kind: .backendUnavailable(.tmux),
            message: "tmux 3.0a on this server is too old. VoiceMux needs 3.1 or later.",
            backendProblem: .unsupportedVersion("3.0a")
        ))
        XCTAssertFalse(reason.allowsAutomaticReconnect)
    }

}
