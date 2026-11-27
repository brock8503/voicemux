import XCTest

@testable import VoiceMux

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
            "split-pane -h",
            "splitp -v",
            "info",
            "server-info",
            "display -p '#{session_name} Time: x'",
            "display -p '#{t:window_activity}'",
            "set -g status-left '#{=10:pane_title}'",
            "display -p '#{?pane_active,yes,no}'",
            "set -g status-left '#{e|+|:1,2}'",
            "show-buffer",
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
            "set -g @voicemux-marker 1",
            "set-option -u '@voicemux_state'",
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
            "set-window-option -q @voicemuxFoo 1",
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
            // Unknown first words fail closed: typos, env assignments and parser directives.
            "frobnicate",
            "resize-panes",
            "FOO=bar",
            "FOO=bar list-windows",
            "%hidden X=1",
            "%if 1",
            "split-p",
            // Default command aliases resolve to refused commands.
            "choose-window",
            "choose-session",
            // Commands that reach outside the session.
            "server-access -a bob",
            "save-buffer /tmp/x",
            "saveb x",
            "load-buffer ~/.ssh/id_rsa",
            "loadb x",
            // Formats expanded a second time.
            "display -p '#{E:status-left}'",
            "display -p '#{T:status-left}'",
            "display -p '#{T;=10:status-left}'",
            "display -p '#{=10;E:status-left}'",
            "display -p '#{l:#{E:x}}'",
            "display -p '#{?1,#{E:x},y}'",
            "display -p '#{#{T:x}}'",
            "set -g status-left '#{E:@payload}'",
            // set -F expands formats in the value.
            "set -gF status-left x",
            "set -Fg status-left x",
            "set -F status-left x",
            "setw -F x y",
            "set-option -F x y",
            "set-window-option -qF x y",
            "set -t work -F x y",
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
            .denied(reason: "new-session would attach VoiceMux's own client to the new session. Add -d to create it detached.")
        )
        guard case .denied(let reason) = TmuxEscapeHatchPolicy.check("run -b 'date'") else {
            return XCTFail("run-shell was allowed")
        }
        XCTAssertTrue(reason.contains("run-shell"), reason)
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check("set -g aggr off"),
            .denied(reason: "set-option can't change `aggr`: VoiceMux relies on window-size, aggressive-resize and its own @voicemux options.")
        )
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check("selectl tiled"),
            .denied(reason: "select-layout would change the pane layout and sizes VoiceMux manages, so the tmux tool can't run it.")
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
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("split-pane"), "split-window")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("splitp"), "split-window")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("server-info"), "show-messages")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("info"), "show-messages")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("choose-window"), "choose-tree")
        XCTAssertEqual(TmuxEscapeHatchPolicy.resolve("choose-session"), "choose-tree")
        XCTAssertNil(TmuxEscapeHatchPolicy.resolve("FOO=bar"))
        XCTAssertNil(TmuxEscapeHatchPolicy.resolve("%hidden"))
    }

    func testUnknownCommandsAndDoubleExpansionExplainThemselves() {
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check("FOO=bar list-windows"),
            .denied(reason: "`FOO=bar` isn't a tmux command the tmux tool knows, so it can't run it. Start with a full tmux command name such as list-windows.")
        )
        XCTAssertTrue(TmuxEscapeHatchPolicy.expandsFormatTwice("#{T;=10:x}"))
        XCTAssertFalse(TmuxEscapeHatchPolicy.expandsFormatTwice("#{TERM}"), "a variable, not a modifier")
        XCTAssertFalse(TmuxEscapeHatchPolicy.expandsFormatTwice("#{x} T:y"))
    }

    func testEscapesThatHideAFormatJobAreDenied() {
        for command in [
            #"display -p "\u0023(touch x)""#,
            #"display -p "\U00000023(touch x)""#,
            #"display -p "\043(touch x)""#,
            #"display -p \043(touch\ x)"#,
            ##"display -p "#\(touch x)""##,
            #"display -p #\(touch\ x)"#,
            #"display -p "\e]0;x""#,
            #"display -p "a\nb""#,
            #"set -g status-left "\u0023{E:x}""#,
            #"display -p x\"#,
            "display -p \"$X\"",
            "display -p $X",
            "display -p ${X}",
            "display -p 'x'\nkill-server",
            "display -p x;kill-server\n",
        ] {
            guard case .denied(let reason) = TmuxEscapeHatchPolicy.check(command) else {
                XCTFail("allowed: \(command)")
                continue
            }
            XCTAssertFalse(reason.isEmpty, command)
        }
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.check(#"display -p "\u0023(id)""#),
            .denied(reason: "`\\u` is a tmux escape the tmux tool can't check, so it can't run the command. Write the character itself.")
        )
    }

    func testLiteralEscapesAndQuotedDollarsAreAllowed() {
        for command in [
            #"display -p "a \"b\"""#,
            #"display -p "\$HOME""#,
            "display -p '$HOME'",
            "display -p '\\u0023'",
            #"display -p a\ b"#,
            "display -p $",
            "display -p 'a$'",
        ] {
            XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command)
        }
    }

    func testAppendingToAFormatOptionIsDenied() {
        for command in [
            "set -ga @p '(touch x)'",
            "set -g -a @p x",
            "set -ag status-left x",
            "set -a status-right x",
            "setw -ga window-status-format x",
            "setw -ga window-status-current-format x",
            "set -ga status-format[0] x",
            "set -ga set-titles-string x",
            "setw -ga pane-border-format x",
            "setw -ga automatic-rename-format x",
            "set -ga status-l x",
            "set-option -qga window-status-separator x",
            "set -g --append @p x",
            "set -g @p '#'",
            "set -g status-left 'x#'",
            "setw -g window-status-format '##'",
        ] {
            guard case .denied(let reason) = TmuxEscapeHatchPolicy.check(command) else {
                XCTFail("allowed: \(command)")
                continue
            }
            XCTAssertFalse(reason.isEmpty, command)
        }
        for command in [
            "set -g @p '(touch x)'",
            "set -ga terminal-overrides ',xterm*:Tc'",
            "set -ta mouse on",
            "set -g status-left '#{session_name}'",
            "set -ga update-environment ' FOO'",
        ] {
            XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command)
        }
    }

    func testSplitJobAcrossTwoSetsIsDenied() {
        guard case .denied = TmuxEscapeHatchPolicy.check("set -g @p '#'") else { return XCTFail("first allowed") }
        guard case .denied = TmuxEscapeHatchPolicy.check("set -ga @p '(touch x)'") else { return XCTFail("second allowed") }
    }

    func testPrependScalarsCannotHideAConstruct() {
        for prepend in ["\u{600}", "\u{605}", "\u{110BD}"] {
            for command in [
                "display-message \(prepend)#(touch /tmp/x)",
                "display -p '\(prepend)#(touch /tmp/x)'",
                "display -p \"\(prepend)\\043(x)\"",
                "display -p x\(prepend);kill-server",
                "display -p \(prepend)$HOME",
                "display -p 'x\(prepend)' ;kill-server",
                "display -p \"x\(prepend)\" ;kill-server",
                "display -p '#{\(prepend)E:status-left}'",
                "set -g @p 'x\(prepend)#'",
                "set -ga @p\(prepend) x",
                "\(prepend)#",
            ] {
                guard case .denied = TmuxEscapeHatchPolicy.check(command) else {
                    XCTFail("allowed: \(command.unicodeScalars.map { String($0.value, radix: 16) })")
                    continue
                }
            }
            XCTAssertEqual(
                TmuxEscapeHatchPolicy.words("set -g 'a\(prepend)' b \"c\(prepend)\" d"),
                ["set", "-g", "a\(prepend)", "b", "c\(prepend)", "d"],
                "quote state stays in step"
            )
        }
    }

    func testLeadingTildeIsDenied() {
        for command in ["display -p ~", "display -p ~/x", "display -p ~root", #"display -p x "~""#, "display -p ''~"] {
            guard case .denied = TmuxEscapeHatchPolicy.check(command) else {
                XCTFail("allowed: \(command)")
                continue
            }
        }
        for command in ["display -p '~'", "display -p a~b", #"display -p \~"#] {
            XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command)
        }
    }

    func testWordsFollowTmuxQuoting() {
        XCTAssertEqual(
            TmuxEscapeHatchPolicy.words(#"  set -g 'a b' "c \"d\"" e\ f ''"#),
            ["set", "-g", "a b", #"c "d""#, "e f", ""]
        )
    }
}
