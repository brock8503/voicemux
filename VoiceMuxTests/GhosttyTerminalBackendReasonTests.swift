import XCTest
@testable import VoiceMux

/// A tmux that isn't there or won't start: the reason says which, and carries the backend problem the panel and
/// the pill word it by.
final class GhosttyTerminalBackendReasonTests: XCTestCase {
    /// The launch runs on a pty, so what the script and the shell print arrives as startup output, with
    /// carriage returns. Where nothing can run, the words depend on whether a path is set.
    func testATmuxThatIsNotThereIsUnavailable() {
        let failure = SSHTmuxControlTransportError.remoteExit(
            127,
            diagnostics: diagnostics(messages: "voicemux: not found: tmux\r\n")
        )

        XCTAssertEqual(
            GhosttyTerminalDisconnectReasonClassifier.tmuxStartFailure(failure, tmuxPath: nil),
            TerminalDisconnectReason(
                kind: .backendUnavailable(.tmux),
                message: "tmux isn’t on the server. Install it, or set its path in Edit Server.",
                backendProblem: .notFound
            )
        )
        XCTAssertEqual(
            GhosttyTerminalDisconnectReasonClassifier.tmuxStartFailure(failure, tmuxPath: "/opt/tools/tmux"),
            TerminalDisconnectReason(
                kind: .backendUnavailable(.tmux),
                message: "VoiceMux can't run tmux from /opt/tools/tmux. Check the path in Edit Server.",
                backendProblem: .notAtPath("/opt/tools/tmux")
            )
        )
    }

    /// The shell's own line, captured on Debian with dash, follows both copies of the ready marker.
    func testATmuxTheServerCannotStartShowsTheServersWords() {
        let reason = GhosttyTerminalDisconnectReasonClassifier.tmuxStartFailure(
            SSHTmuxControlTransportError.remoteExit(
                126,
                diagnostics: diagnostics(
                    messages: "\r\nvoicemux-ready:1\r\n\r\nvoicemux-ready:1\r\nsh: 1: exec: /opt/tools/tmux: Exec format error\r\n"
                )
            ),
            tmuxPath: "/opt/tools/tmux"
        )

        let shellLine = "sh: 1: exec: /opt/tools/tmux: Exec format error"
        XCTAssertEqual(reason, TerminalDisconnectReason(
            kind: .backendUnavailable(.tmux),
            message: "Running /opt/tools/tmux failed.",
            detail: shellLine,
            backendProblem: .couldNotStart(path: "/opt/tools/tmux", message: shellLine)
        ))
    }

    private func diagnostics(messages: String) -> SSHTmuxStartupDiagnostics {
        SSHTmuxStartupDiagnostics(
            stdoutByteCount: messages.utf8.count,
            stderrByteCount: 0,
            extendedDataByteCount: 0,
            stderrPreview: nil,
            extendedDataPreview: nil,
            startupOutputPreview: nil,
            messages: messages
        )
    }
}
