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
