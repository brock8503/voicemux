import XCTest
@testable import VoiceMux

/// Every control-mode command the UI tests' tmux server answers, with the exact reply it gives: each `run` case,
/// and the commands each case turns away, in order on one server so that changes show in later replies.
final class SimulatedTmuxServerCommandTests: XCTestCase {
    struct Scenario {
        let name: String
        let make: () -> SimulatedTmuxServer
        let lines: [String]
    }

    private static func twoWindows() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 3, name: "logs", panes: [4])
        ])
    }

    static var scenarios: [Scenario] { [
        Scenario(name: "queries", make: {
            var server = twoWindows()
            server.otherClientNames = ["/dev/pts/1"]
            server.paneCommands = [1: "vim"]
            server.paneAgentStates = [0: "working"]
            return server
        }, lines: [
            "display-message -p '#{version}'",
            "display-message -p '#{@voicemux-rev}'",
            "display-message -p '#{client_name}\t#{session_id}'",
            "list-clients -F '#{client_name}\t#{session_id}'",
            "list-clients",
            "display-message -p '#{client_name}'",
            "display-message -p '#{session_name}'",
            "display-message -p '\(TmuxServerIdentity.format)'",
            "display-message -p '#{session_id}'",
            "display-message -p '#{pane_id}'",
            "display-message -t %1 -p '#{pane_width} #{pane_height}'",
            "display-message -t %9 -p '#{pane_width}'",
            "display-message -t %1 -p '#{pane_current_command}'",
            "display-message -t %9 -p '#{pane_current_command}'",
            "list-windows -F '#{window_id} #{window_layout}'",
            "list-windows -F '#{window_id} #{window_zoomed_flag}'",
            "list-windows -F '#{window_id} #{window_index}'",
            "list-windows",
            "list-panes -a -F '#{pane_id} #{pane_title}'",
            "list-panes -t @0 -F '#{pane_id};#{pane_current_command};#{pane_current_path}'",
            "list-panes -F '#{pane_id};#{pane_current_command};#{pane_current_path}'",
            "list-panes -t @0 -F '\(TmuxAlternateScreenMonitor.format)'",
            "list-panes -t @1",
            "list-panes",
            "capture-pane -p -t %0",
            "unknown-command -t %0"
        ]),
        Scenario(name: "version with pauses", make: {
            var server = twoWindows()
            server.redraw = .init(list: "client_pause")
            return server
        }, lines: ["display-message -p '#{version}'"]),
        Scenario(name: "identity unanswered", make: {
            var server = twoWindows()
            server.answersIdentityQuery = false
            return server
        }, lines: ["display-message -p '\(TmuxServerIdentity.format)'"]),
        Scenario(name: "environment and options", make: {
            var server = twoWindows()
            server.options = ["@voicemux-theme": "latte"]
            return server
        }, lines: [
            "set-environment -g VOICEMUX_X 'one two'",
            "set-environment -g VOICEMUX_Y",
            "show-environment -g VOICEMUX_X",
            "show-environment -g VOICEMUX_NONE",
            "show-environment VOICEMUX_X",
            "set-option -s @voicemux-a 'on'",
            "set-option -s @voicemux-b",
            "show-options -s",
            "set-option -su @voicemux-a",
            "set-option -g @voicemux-c 'x'",
            "show-options -s",
            "show-options -gv prefix",
            "show-options -gv @voicemux-none",
            "show-options -g",
            "list-keys -T prefix",
            "list-keys -T root",
            "list-keys"
        ]),
        Scenario(name: "sessions and clients", make: {
            var server = twoWindows()
            server.otherClientNames = ["/dev/pts/1", "/dev/pts/2"]
            return server
        }, lines: [
            "rename-session -t main 'work'",
            "rename-session -t work",
            "display-message -p '#{session_name}'",
            "detach-client -t '/dev/pts/1'",
            "detach-client",
            "list-clients -F '#{client_name}\t#{session_id}'",
            "new-session -d -s 'other'",
            "kill-session -t '=other'",
            "new-session -d",
            "new-session -s 'attached'",
            // The attached session goes, and the client with it: nothing answers after.
            "kill-session -t 'work'",
            "kill-session"
        ]),
        Scenario(name: "windows", make: { twoWindows() }, lines: [
            "new-window -n 'tests'",
            "new-window",
            "select-window -t @1",
            "select-window -t %1",
            "rename-window -t @1 'renamed'",
            "rename-window -t @9 'none'",
            "rename-window -t @1",
            "move-window -s @1 -t :5",
            "move-window -s @1 -t :7",
            "move-window -s @1 -t :0",
            "move-window -s @9 -t :7",
            "move-window -s @1 -t 7",
            "move-window -s @1",
            "swap-window -s @0 -t @1",
            "swap-window -d -s @0 -t @1",
            "swap-window -s @0 -t @9",
            "select-layout -t @0 even-horizontal",
            "select-layout -t @9 even-horizontal",
            "kill-window -t @9",
            "kill-window -t %0",
            "list-windows -F '#{window_id} #{window_index}'"
        ]),
        Scenario(name: "panes", make: { twoWindows() }, lines: [
            "select-pane -t %1 -T 'editor'",
            "select-pane -t %9 -T 'nothing'",
            "select-pane -t %1 -T",
            "list-panes -a -F '#{pane_id} #{pane_title}'",
            "select-pane -t %0 -R",
            "select-pane -t %1 -R",
            "select-pane -L",
            "select-pane -t %9 -D",
            "select-pane -U",
            "select-pane -t %4",
            "select-pane -t @0",
            "select-pane -t %0 -Z",
            "resize-pane -Z -t %0",
            "select-pane -t %1 -Z",
            "resize-pane -Z -t %0",
            "split-window -h -t %1",
            "split-window",
            "join-pane -h -s %4 -t %0",
            "join-pane -s %4",
            "kill-pane -t %4",
            "kill-pane -t @0",
            "kill-pane -t %0",
            "list-panes"
        ]),
        Scenario(name: "pane resizes", make: { twoWindows() }, lines: [
            "resize-pane -t %0 -R 5",
            "resize-pane -t %1 -L 3",
            "resize-pane -t %0 -L 30",
            "resize-pane -t %0 -U 2",
            "resize-pane -t %4 -R 4",
            "resize-pane -t @0 -L 2",
            "resize-pane -t %9 -L 2",
            "list-windows -F '#{window_id} #{window_layout}'"
        ]),
        Scenario(name: "client size and pauses", make: {
            var server = twoWindows()
            server.followsClientSize = true
            return server
        }, lines: [
            "refresh-client -C 100x50",
            "refresh-client -C 100,50",
            "refresh-client -A '%0:pause'",
            "refresh-client -A '%0:continue'",
            "refresh-client -A '%9:on'",
            "refresh-client -f pause-after=2",
            "list-windows -F '#{window_id} #{window_layout}'"
        ]),
        Scenario(name: "captures", make: {
            var server = twoWindows()
            server.scrollbackLines = 8
            server.rows = 4
            return server
        }, lines: [
            "capture-pane -p -t %0"
        ]),
        Scenario(name: "captures after printing", make: {
            var server = twoWindows()
            server.scrollbackLines = 8
            server.rows = 4
            server.hasPrinted = true
            return server
        }, lines: [
            "capture-pane -p -t %0",
            "capture-pane -p -e -J -S -2 -E -1 -t %0",
            "capture-pane -p -a -t %0"
        ]),
        Scenario(name: "ruler captures", make: {
            var server = twoWindows()
            server.rulerWidths = [0: 12]
            return server
        }, lines: [
            "capture-pane -p -t %0",
            "capture-pane -p -t %1"
        ])
    ] }

    /// Each line's reply, as `SimulatedTmuxServer.answer` frames it, in order.
    static func replies(_ scenario: Scenario) -> [String] {
        var server = scenario.make()
        return scenario.lines.map { server.answer($0) }
    }

    /// One line's reply, as `simulated-tmux-replies.json` holds it beside the line it answers.
    struct Reply: Codable, Equatable {
        var line: String?
        var reply: String
    }

    /// The replies the server gave before its commands moved to a table (`simulated-tmux-replies.json`).
    private func golden() throws -> [String: [Reply]] {
        let url = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "simulated-tmux-replies", withExtension: "json")
        )
        return try JSONDecoder().decode([String: [Reply]].self, from: Data(contentsOf: url))
    }

    func testEveryCommandRepliesAsItDid() throws {
        let golden = try golden()
        XCTAssertEqual(Set(golden.keys), Set(Self.scenarios.map(\.name)))
        for scenario in Self.scenarios {
            let expected = try XCTUnwrap(golden[scenario.name], "no replies for \(scenario.name)")
            let actual = Self.replies(scenario)
            XCTAssertEqual(actual.count, expected.count, scenario.name)
            for (index, line) in scenario.lines.enumerated() where index < min(actual.count, expected.count) {
                XCTAssertEqual(expected[index].line, line, "\(scenario.name): the fixture's line \(index)")
                XCTAssertEqual(actual[index], expected[index].reply, "\(scenario.name): \(line)")
            }
        }
    }
}
