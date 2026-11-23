import XCTest

@testable import Remux

final class TmuxEscapeHatchPolicyTests: XCTestCase {
    func testAllowedCommands() {
        for command in [
            "list-sessions",
            "ls -F '#{session_name}'",
            "display-message -p '#{pane_id}'",
            "send-keys -t %1 'make test' Enter",
            "capture-pane -p -t %1",
            "kill-session -t '=old'",
            "new-session -d -s scratch",
            "new -d",
            "new -s scratch -d",
            "new-session -dP -F '#{session_id}'",
            "new-session -c /tmp -d",
            "run-shell -b 'sleep 1'",
            "run -b 'date'",
            "if-shell -b 'true' 'display-message ok'",
            "if -bF 1 'display ok'",
            "set-option -g status-left 'x'",
            "set -g mouse on",
            "setw -g mode-keys vi",
            "show-options -g window-size",
            "split-window -h",
            "  list-windows",
            "frobnicate",
            "resize-panes",
        ] {
            XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command)
        }
    }

    func testDeniedCommands() {
        for command in [
            "",
            "   ",
            "# just a note",
            "refresh-client -C 80x24",
            "refresh -S",
            "resize-pane -Z",
            "resizep -t %1 -x 10",
            "resize-window -A",
            "resizew -x 100",
            "set-option -g window-size latest",
            "set -g window-size manual",
            "set-window-option aggressive-resize on",
            "setw -g aggressive-resize off",
            "set -g @remux-marker 1",
            "set-option -u '@remux_state'",
            "detach-client",
            "detach",
            "kill-server",
            "kill-ser",
            "kill-s",
            "switch-client -t other",
            "switchc -n",
            "attach-session -t other",
            "attach -d",
            "new-session -s foo",
            "new",
            "new -c -d",
            "new 'vim -d'",
            "new -- -d",
            "wait-for done",
            "wait -S done",
            "run-shell 'sleep 10'",
            "run 'date'",
            "run -d 1 'date'",
            "if-shell 'true' 'display ok'",
            "if -F 1 'display ok'",
            "if -t -b 'true' 'display ok'",
            "source-file ~/.tmux.conf",
            "source ~/.tmux.conf",
            "sou ~/.tmux.conf",
            "'kill-server'",
        ] {
            guard case .denied(let reason) = TmuxEscapeHatchPolicy.check(command) else {
                XCTFail("allowed: \(command)")
                continue
            }
            XCTAssertFalse(reason.isEmpty, command)
        }
    }

    func testDeniedReasonsTellTheModelHowToProceed() {
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check("new -s x"),
            .denied(reason: "new-session would attach Remux's own client to the new session. Add -d to create it detached.")
        )
        guard case .denied(let reason) = TmuxEscapeHatchPolicy.check("run 'date'") else {
            return XCTFail("run without -b was allowed")
        }
        XCTAssertTrue(reason.contains("-b"), reason)
    }

    func testResolvesNamesAsTmuxDoes() {
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("refresh"), "refresh-client")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("set"), "set-option")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("setw"), "set-window-option")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("if"), "if-shell")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("source"), "source-file")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("kill-ser"), "kill-server")
        XCTAssertNil(TmuxEscapeHatchPolicy.resolve("kill-s"), "ambiguous: kill-server and kill-session")
        XCTAssertNil(TmuxEscapeHatchPolicy.resolve("bogus"))
    }

    func testWordsFollowTmuxQuoting() {
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.words(#"  set -g 'a b' "c \"d\"" e\ f ''"#),
            ["set", "-g", "a b", #"c "d""#, "e f", ""]
        )
    }
}
