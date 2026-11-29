import XCTest
@testable import VoiceMux

final class TerminalLocationTitleTests: XCTestCase {
    private let window = TerminalNavigationWindow(id: UUID(), name: "editor", paneCount: 2, isCurrent: true)

    private func pane(_ title: String, current: Bool) -> TerminalNavigationPane {
        TerminalNavigationPane(id: UUID(), title: title, detail: "", isCurrent: current)
    }

    func testTmuxTitleNamesTheCurrentPane() {
        let title = TerminalLocationTitle.make(
            sessionName: "main", window: window,
            panes: [pane("zsh", current: false), pane("vim", current: true)], showsPane: true
        )
        XCTAssertEqual(title, TerminalLocationTitle(session: "main", window: "editor", pane: "2 vim"))
    }

    func testTitleWithoutPaneOverviewHasNoPane() {
        let title = TerminalLocationTitle.make(
            sessionName: "main", window: window, panes: [pane("vim", current: true)], showsPane: false
        )
        XCTAssertEqual(title, TerminalLocationTitle(session: "main", window: "editor", pane: nil))
    }

    func testSinglePaneWindowStillNamesItsPane() {
        let title = TerminalLocationTitle.make(
            sessionName: "main", window: window, panes: [pane("zsh", current: true)], showsPane: true
        )
        XCTAssertEqual(title.pane, "1 zsh")
    }
}
