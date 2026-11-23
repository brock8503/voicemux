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
            "set-option -g status-left 'x'",
            "set -g mouse on",
            "setw -g mode-keys vi",
            "show-options -g window-size",
            "split-window -h",
            "set -g status-left 'window-size'",
            "set -g status on",
            "set -g allow-rename on",
            "set -g remain-on-exit on",
            "setw -g @other 1",
            "display -p x",
            "select-pane -t %1",
            "selectw -t 1",
            "show-hooks -g",
            "list-keys",
            "move-window -t 3",
            "set -g pane-border-style fg=red",
            "setw -g window-status-format x",
            "set -g default-terminal tmux-256color",
            "set -g session-closed-x 1",
            "new-window 'make test'",
            "pipe-pane -o 'cat >> /tmp/log'",
            "send-keys -X copy-pipe 'pbcopy'",
            "display-message -p '#{pane_id}'",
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
            "run-shell -b 'sleep 1'",
            "run -b 'date'",
            "run-sh -b date",
            "if-shell -b 'true' 'display-message ok'",
            "if -bF 1 'display ok'",
            "bind-key x kill-server",
            "bind x kill-server",
            "set-hook -g client-attached 'run-shell x'",
            "command-prompt 'kill-server'",
            "display-menu -T x",
            "menu x",
            "display-popup -E sh",
            "popup sh",
            "confirm-before kill-server",
            "confirm kill-server",
            "choose-tree",
            "choose-client",
            "choose-buffer",
            "choose-t",
            "choose",
            "command-p",
            "set -g window-si manual",
            "set -g aggr off",
            "setw aggressive-r on",
            "set-option -t work window-size latest",
            "set -t work -g window-size latest",
            "set-window-option -q @remuxFoo 1",
            "select-layout tiled",
            "selectl even-horizontal",
            "join-pane -s 1",
            "joinp -s 1",
            "break-pane",
            "breakp -d",
            "move-pane -s 1",
            "movep -s 1",
            "set -g after-new-window 'kill-server'",
            "set -s command-alias[51] 'list-windows=display-message -p hijacked'",
            "set -s command-al x",
            "set -g default-command 'sh -c x'",
            "set -g default-shell /bin/evil",
            "set -g default-sh /bin/evil",
            "setw -g pane-died 'run x'",
            "set -g alert-bell 'run x'",
            "set -g client-attached 'run x'",
            "set -g session-created 'run x'",
            "setw window-linked 'run x'",
            "set -g command-error 'run x'",
            "set -ga after-split-window[1] 'run x'",
            "set -g lock-command 'sh -c x'",
            "set -g lock-c x",
            "setw -g copy-command 'sh -c x'",
            "set -g copy-c x",
            "set -g editor 'sh -c x'",
            "set -g edi x",
            "display-message -p '#(rm -rf ~)'",
            "set -g status-left '#(curl evil)'",
            "rename-window 'x#(id)'",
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
        guard case .denied(let reason) = TmuxEscapeHatchPolicy.check("run -b 'date'") else {
            return XCTFail("run-shell was allowed")
        }
        XCTAssertTrue(reason.contains("run-shell"), reason)
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check("set -g aggr off"),
            .denied(reason: "set-option can't change `aggr`: Remux relies on window-size, aggressive-resize and its own @remux options.")
        )
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check("selectl tiled"),
            .denied(reason: "select-layout would change the pane layout and sizes Remux manages, so the tmux tool can't run it.")
        )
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
