import XCTest
@testable import VoiceMux

/// The exact reason `TmuxEscapeHatchPolicy` gives for each command it refuses by name, and for each way it refuses
/// `set-option`, so a change to how it decides can't change what the agent is told.
final class TmuxEscapeHatchPolicyReasonTests: XCTestCase {
    private func assertDenied(_ command: String, _ reason: String, line: UInt = #line) {
        XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .denied(reason: reason), command, line: line)
    }

    func testEachCommandRefusedByNameGivesItsReason() {
        // Each says why, then ", so the tmux tool can't run it."
        let reasons: [String: String] = [
            "refresh-client": "refresh-client changes how VoiceMux's own tmux client is sized and fed",
            "detach-client": "detach-client would disconnect VoiceMux from tmux",
            "kill-server": "kill-server would end every tmux session and VoiceMux's connection",
            "switch-client": "switch-client would move VoiceMux's own client to another session",
            "attach-session": "attach-session would move VoiceMux's own client to another session",
            "wait-for": "wait-for would block VoiceMux's tmux command queue",
            "source-file": "source-file runs a file of arbitrary tmux commands",
            "server-access": "server-access changes which users can reach the tmux server"
        ]
        for (command, why) in reasons { assertDenied(command, why + ", so the tmux tool can't run it.") }
    }

    func testBufferFilesAreRefusedByName() {
        for name in ["save-buffer", "load-buffer"] {
            assertDenied(
                "\(name) /tmp/x", "\(name) writes or reads files on the server, so the tmux tool can't run it."
            )
        }
    }

    func testSetOptionReasons() {
        assertDenied(
            "set-option -gF status-left x",
            "set-option -F expands formats in the value, which could run a hidden #() job, "
                + "so the tmux tool can't run it."
        )
        assertDenied(
            "set-window-option -g @voicemux-x 1",
            "set-window-option can't change `@voicemux-x`: VoiceMux relies on window-size, aggressive-resize and its "
                + "own @voicemux options."
        )
        assertDenied(
            "set-option -g default-shell /bin/sh",
            "set-option can't change `default-shell`: its value runs as a command (a hook, alias or shell) that the "
                + "tmux tool can't check first."
        )
        assertDenied(
            "set-option -ga status-left x",
            "set-option -a can't append to `status-left`: tmux expands it as a format, and appended text could "
                + "complete a #() job. Set the whole value at once."
        )
        assertDenied(
            "set-option -g status-left 'a#'",
            "set-option can't set a value ending in `#`: text added after it could make a #() job. "
                + "End the value with another character."
        )
    }

    func testWhatIsLeftIsAllowed() {
        for command in ["set-option -g status on", "set-option -g", "set-option -ga status-style bg=red",
                        "new-session -d -s x", "list-windows", "resize-pane -L 5"] {
            XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command)
        }
    }
}
