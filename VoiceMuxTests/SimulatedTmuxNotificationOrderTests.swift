import XCTest
@testable import VoiceMux

/// The UI tests' tmux server sends the notifications a command's change makes after that command's `%end`, as tmux
/// 3.8 does: a real server answered `new-window`, `split-window -h` and `kill-pane` with `%begin`, `%end` and then
/// `%window-add`, `%window-pane-changed` and `%layout-change`, and a `;` line with each command's notifications
/// between its `%end` and the next command's `%begin`.
final class SimulatedTmuxNotificationOrderTests: XCTestCase {
    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 1, name: "window-1", panes: [2])
        ])
    }

    /// The answer's lines, each notification as its name and each reply block line as `%begin` or `%end`.
    private func shape(of answer: String) -> [String] {
        answer.components(separatedBy: "\n").filter { $0.hasPrefix("%") }
            .map { String($0.prefix { $0 != " " }) }
    }

    func testANewWindowsNotificationsFollowItsEnd() {
        var tmux = server()
        let shape = shape(of: tmux.answer("new-window"))
        XCTAssertEqual(shape.prefix(2), ["%begin", "%end"], "\(shape)")
        XCTAssertTrue(shape.contains("%window-add"), "\(shape)")
    }

    func testASplitsNotificationsFollowItsEnd() {
        var tmux = server()
        let shape = shape(of: tmux.answer("split-window -h -t %2"))
        XCTAssertEqual(shape.prefix(2), ["%begin", "%end"], "\(shape)")
        XCTAssertTrue(shape.contains("%layout-change"), "\(shape)")
    }

    func testAKilledPanesNotificationsFollowItsEnd() {
        var tmux = server()
        let shape = shape(of: tmux.answer("kill-pane -t %1"))
        XCTAssertEqual(shape.prefix(2), ["%begin", "%end"], "\(shape)")
        XCTAssertTrue(shape.contains("%layout-change"), "\(shape)")
    }

    /// tmux 3.8 tells a new window's client of the switch before the window: `%session-window-changed`, then
    /// `%window-add`.
    func testANewWindowIsSelectedBeforeItIsAdded() {
        var tmux = server()
        let shape = shape(of: tmux.answer("new-window"))
        XCTAssertEqual(shape, ["%begin", "%end", "%session-window-changed", "%window-add"])
    }

    /// Killing the client's own window: tmux 3.8 says `%session-window-changed` for the next window, then
    /// `%window-close`.
    func testKillingTheCurrentWindowSelectsTheNextBeforeClosingIt() {
        var tmux = server()
        let shape = shape(of: tmux.answer("kill-window -t @0"))
        XCTAssertEqual(shape, ["%begin", "%end", "%session-window-changed", "%window-close"])
    }

    /// Killing another window says only `%window-close`.
    func testKillingAnotherWindowOnlyClosesIt() {
        var tmux = server()
        let shape = shape(of: tmux.answer("kill-window -t @1"))
        XCTAssertEqual(shape, ["%begin", "%end", "%window-close"])
    }

    /// `resize-pane` with a size or a direction: tmux 3.8 sends one `%layout-change`, and a second, the same, when
    /// the window's panes lie along that way, whether or not a border moved.
    func testResizingAlongASplitSendsTwoLayoutChanges() {
        var tmux = server()
        for command in ["resize-pane -x 30 -t %0", "resize-pane -x 30 -t %0", "resize-pane -L 3 -t %0"] {
            let shape = shape(of: tmux.answer(command))
            XCTAssertEqual(shape, ["%begin", "%end", "%layout-change", "%layout-change"], command)
        }
    }

    func testResizingASinglePaneOrAcrossASplitSendsOneLayoutChange() {
        var tmux = server()
        for command in ["resize-pane -x 30 -t %2", "resize-pane -y 8 -t %0", "resize-pane -U 2 -t %0"] {
            let shape = shape(of: tmux.answer(command))
            XCTAssertEqual(shape, ["%begin", "%end", "%layout-change"], command)
        }
    }

    /// In a `;` line each command's notifications come before the next command's `%begin`.
    func testEachChainedCommandsNotificationsComeBeforeTheNextBegin() {
        var tmux = server()
        let shape = shape(of: tmux.answer("split-window -h -t %2 ; display-message -p x"))
        let notifications = shape.filter { $0 != "%begin" && $0 != "%end" }
        XCTAssertEqual(Array(shape.prefix(2)), ["%begin", "%end"], "\(shape)")
        XCTAssertEqual(Array(shape.suffix(2)), ["%begin", "%end"], "\(shape)")
        XCTAssertEqual(shape.count, notifications.count + 4, "\(shape)")
    }
}
