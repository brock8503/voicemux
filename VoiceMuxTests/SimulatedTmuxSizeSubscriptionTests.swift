import XCTest
@testable import VoiceMux

/// The UI tests' tmux server answers libghostty's `remux-size` subscription as tmux does: once subscribed, after a
/// command's reply, a `%subscription-changed` line for each pane whose size isn't the one it last sent, every pane at
/// first. A real 3.8 server at 80x24 sent `%0 80 24` on subscribing, `%0 80 23` when `pane-border-status top` was set
/// (with no `%layout-change`), `%0 80 11` and `%1 80 11` for a split down, and only `%0 80 12` with the border off.
final class SimulatedTmuxSizeSubscriptionTests: XCTestCase {
    private static let subscribe = "refresh-client -f pause-after=10 -B 'remux-size:%*:#{pane_id} #{pane_width} "
        + "#{pane_height}'"

    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
    }

    private func sizes(in answer: String) -> [String] {
        answer.split(separator: "\n").filter { $0.hasPrefix("%subscription-changed remux-size ") }.map(String.init)
    }

    private func line(_ pane: UInt64, _ width: Int, _ height: Int) -> String {
        "%subscription-changed remux-size $42 @0 0 %\(pane) : %\(pane) \(width) \(height)"
    }

    func testSubscribingSendsEveryPanesSizeAfterTheReply() {
        var tmux = server()
        let answer = tmux.answer(Self.subscribe)
        XCTAssertEqual(sizes(in: answer), [line(0, 83, 44)])
        XCTAssertTrue(answer.hasPrefix("%begin ") && answer.hasSuffix(" 1\n" + line(0, 83, 44) + "\n"), answer)
        XCTAssertEqual(tmux.pauseAfter, .seconds(10))
    }

    func testABorderLineSetWhileAttachedSendsTheNewSizeAndNoLayoutChange() {
        var tmux = server()
        _ = tmux.answer(Self.subscribe)
        let answer = tmux.answer("set-option -g pane-border-status top")
        XCTAssertEqual(sizes(in: answer), [line(0, 83, 43)])
        XCTAssertFalse(answer.contains("%layout-change"), answer)
    }

    func testASplitSendsOnlyThePanesWhoseSizeChanged() {
        var tmux = server()
        _ = tmux.answer(Self.subscribe)
        _ = tmux.answer("set-option -g pane-border-status top")
        XCTAssertEqual(sizes(in: tmux.answer("split-window -v -t %0")), [line(0, 83, 21), line(1, 83, 21)])
        XCTAssertEqual(sizes(in: tmux.answer("set-option -g pane-border-status off")), [line(0, 83, 22)])
        XCTAssertEqual(sizes(in: tmux.answer("select-pane -t %1")), [])
    }

    func testNoSizesWithoutTheSubscription() {
        var tmux = server()
        XCTAssertEqual(sizes(in: tmux.answer("split-window -v -t %0")), [])
    }
}
