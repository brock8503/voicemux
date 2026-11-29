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
        XCTAssertEqual(title, TerminalLocationTitle(session: "main", window: "editor", pane: "vim"))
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
        XCTAssertEqual(title.pane, "zsh")
    }

    func testPaneRowsUseTheTitleThenTheCommandThenAPlaceholder() {
        func pane(_ title: String?, _ command: String) -> GhosttyPaneSelectionSheetRenderProjection.Pane {
            GhosttyPaneSelectionSheetRenderProjection.Pane(
                id: UUID(), frame: nil, currentCommand: command, currentPath: "/tmp", title: title
            )
        }
        let projection = GhosttyPaneSelectionSheetRenderProjection(
            panes: [pane("claude-lossy", "abduco"), pane("", "bash"), pane(nil, "zsh"), pane("", " ")],
            selectedPaneID: nil, isServerZoomed: false
        )
        XCTAssertEqual(
            TerminalNavigationProjection.panes(projection).map(\.title),
            ["claude-lossy", "bash", "zsh", "Pane 4"]
        )
    }
}
