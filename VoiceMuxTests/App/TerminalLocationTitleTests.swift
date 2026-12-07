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

    func testPaneDetailIsItsPathWithHomeAsTilde() {
        XCTAssertEqual(TerminalNavigationProjection.displayPath("/Users/kyle/Development/remux"), "~/Development/remux")
        XCTAssertEqual(TerminalNavigationProjection.displayPath("/home/kyle"), "~")
        XCTAssertEqual(TerminalNavigationProjection.displayPath("/root/src"), "~/src")
        XCTAssertEqual(TerminalNavigationProjection.displayPath("/tmp/build"), "/tmp/build")
        XCTAssertEqual(TerminalNavigationProjection.displayPath(""), "")
    }

    func testTitleLeavesOutThePaneUntilItsNameIsKnown() {
        let projection = GhosttyPaneSelectionSheetRenderProjection(
            panes: [.init(id: UUID(), frame: nil, currentCommand: "", currentPath: "", title: nil)],
            selectedPaneID: nil, isServerZoomed: false
        )
        var panes = TerminalNavigationProjection.panes(projection)
        panes = panes.map { TerminalNavigationPane(id: $0.id, title: $0.title, detail: $0.detail, isCurrent: true, isNamed: $0.isNamed) }
        XCTAssertEqual(panes.first?.title, "Pane 1", "the menu still lists it")
        let title = TerminalLocationTitle.make(sessionName: "main", window: window, panes: panes, showsPane: true)
        XCTAssertEqual(title, TerminalLocationTitle(session: "main", window: "editor", pane: nil))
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

    /// Two shells in one window are both "zsh": each takes its place in the window, in the list and the title.
    func testPanesThatShareANameTakeTheirPlace() {
        func pane(_ command: String) -> GhosttyPaneSelectionSheetRenderProjection.Pane {
            GhosttyPaneSelectionSheetRenderProjection.Pane(id: UUID(), frame: nil, currentCommand: command, currentPath: "")
        }
        let projection = GhosttyPaneSelectionSheetRenderProjection(
            panes: [pane("zsh"), pane("vim"), pane("zsh")], selectedPaneID: nil, isServerZoomed: false
        )
        var panes = TerminalNavigationProjection.panes(projection)
        XCTAssertEqual(panes.map(\.title), ["zsh (1)", "vim", "zsh (3)"])
        panes = panes.enumerated().map {
            TerminalNavigationPane(id: $1.id, title: $1.title, detail: $1.detail, isCurrent: $0 == 2, isNamed: $1.isNamed)
        }
        XCTAssertEqual(TerminalLocationTitle.make(sessionName: "main", window: window, panes: panes, showsPane: true).pane, "zsh (3)")
    }
}

/// A window row's agent dots in the navigation menu.
final class TerminalNavigationAgentDotsTests: XCTestCase {
    func testAWindowWithNoAgentHasNoDots() {
        XCTAssertNil(TerminalNavigationAgentDots([]))
    }

    func testTheMostUrgentAgentComesFirst() {
        let dots = TerminalNavigationAgentDots([.idle, .working, .needsAttention, .working])
        XCTAssertEqual(dots?.shown, [.needsAttention, .working, .working, .idle])
        XCTAssertEqual(dots?.more, 0)
    }

    func testPastFourTheRestAreCounted() {
        let dots = TerminalNavigationAgentDots([.idle, .idle, .working, .needsAttention, .idle, .working])
        XCTAssertEqual(dots?.shown, [.needsAttention, .working, .working, .idle], "the most urgent four")
        XCTAssertEqual(dots?.more, 2)
    }

    func testVoiceOverReadsEachStateOnceMostUrgentFirst() {
        XCTAssertEqual(
            TerminalNavigationAgentDots([.idle, .working, .needsAttention, .working])?.accessibilityText,
            "1 agent needs attention, 2 working, 1 idle"
        )
        XCTAssertEqual(TerminalNavigationAgentDots([.needsAttention, .needsAttention])?.accessibilityText, "2 agents need attention")
        XCTAssertEqual(TerminalNavigationAgentDots([.idle, .working])?.accessibilityText, "1 agent working, 1 idle")
        XCTAssertEqual(TerminalNavigationAgentDots([.idle])?.accessibilityText, "1 agent idle")
    }
}
