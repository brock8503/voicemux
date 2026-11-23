import XCTest
@testable import Remux

/// How highlights become outlines and chips on the terminal (plan 13 Task 3).
@MainActor final class AgentOutlineTests: XCTestCase {
    private func action(
        _ id: String, _ target: AgentApprovalTarget?, verb: String = "reading", windowKey: String? = nil
    ) -> AgentHighlight {
        AgentHighlight(
            id: AgentHighlight.actionID(id), target: target, style: .action, label: verb, verb: verb,
            session: "init", windowKey: windowKey
        )
    }

    private func approval(_ id: String, _ target: AgentApprovalTarget) -> AgentHighlight {
        AgentHighlight(id: AgentHighlight.approvalID(id), target: target, style: .approval, label: AgentHighlight.approvalLabel)
    }

    func testOneOutlinePerPaneWithTheNewestVerb() {
        let outlines = AgentOutline.outlines(
            for: [action("a1", .pane("%3")), action("a2", .pane("%5")), action("a3", .pane("%3"), verb: "typing")],
            regions: [:]
        )
        XCTAssertEqual(outlines.map(\.place), [.pane("%3"), .pane("%5")])
        XCTAssertEqual(outlines.map(\.highlight.verb), ["typing", "reading"])
    }

    func testAnApprovalWinsItsPlace() {
        let surface = UUID()
        let outlines = AgentOutline.outlines(
            for: [approval("t1", .pane("%3")), action("a1", .pane("%3"), verb: "typing")],
            regions: ["approval:t1": .pane(surface)]
        )
        XCTAssertEqual(outlines.count, 1)
        XCTAssertEqual(outlines.first?.highlight.style, .approval)
        XCTAssertEqual(outlines.first?.accessibilityIdentifier, "agent.highlight")
    }

    func testAnApprovalInAnotherWindowSharesTheTabWithAWindowAction() {
        let outlines = AgentOutline.outlines(
            for: [action("a1", .window("@1"), verb: "renamed", windowKey: "1"), approval("t1", .pane("%7"))],
            regions: ["approval:t1": .otherWindow]
        )
        XCTAssertEqual(outlines.map(\.place), [.windowTab])
        XCTAssertEqual(outlines.first?.highlight.style, .approval, "the approval wins the windows button")
    }

    func testAnActionOnNoPaneOrWindowDrawsNothing() {
        XCTAssertEqual(AgentOutline.outlines(for: [action("a1", nil, verb: "new window")], regions: [:]), [])
    }

    func testAnApprovalTheTerminalCantPlaceDrawsNothing() {
        XCTAssertEqual(AgentOutline.outlines(for: [approval("t1", .pane("%3"))], regions: [:]), [])
    }

    func testIdentifiersNameThePaneOrTheWindowIndex() {
        let outlines = AgentOutline.outlines(
            for: [action("a1", .pane("%4")), action("a2", .window("@2"), verb: "focused", windowKey: "3")],
            regions: [:]
        )
        XCTAssertEqual(outlines.map(\.accessibilityIdentifier), ["agent.highlight.pane.%4", "agent.highlight.window.3"])
    }

    // MARK: The off-screen chip

    private static let shown = AgentTerminalState(
        server: "mac-mini", session: "init", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 1, name: "shell", active: true),
            AgentWindowSummary(id: "@3", index: 3, name: "logs", active: false),
        ],
        focusedWindow: "@1", focusedPane: "%1", panes: []
    )

    private func text(_ verb: String, server: String? = "mac-mini", session: String = "init", window: String?, pane: String?) -> String {
        AgentOffscreenActivity.text(
            verb: verb,
            target: AgentActionTarget(server: server, session: session, window: window, pane: pane, paneCommand: nil, panePath: nil),
            shown: Self.shown
        )
    }

    func testChipNamesThePaneAndItsWindow() {
        XCTAssertEqual(text("reading", window: "@3", pane: "%4"), "Agent is reading pane %4 in 3:logs")
        XCTAssertEqual(text("typing", window: "@3", pane: "%4"), "Agent is typing in pane %4 in 3:logs")
        XCTAssertEqual(text("split", window: "@3", pane: "%4"), "Agent split pane %4 in 3:logs")
    }

    func testChipNamesAWindow() {
        XCTAssertEqual(text("renamed", window: "@3", pane: nil), "Agent renamed window 3:logs")
    }

    func testChipNamesAnotherSessionOrServer() {
        XCTAssertEqual(text("reading", session: "logs", window: "@9", pane: "%4"), "Agent is reading pane %4 in session logs")
        XCTAssertEqual(
            text("running", server: "build-box", window: "@1", pane: "%1"),
            "Agent is running in pane %1 in session init on build-box"
        )
        XCTAssertEqual(text("new window", session: "logs", window: nil, pane: nil), "Agent opened a new window in session logs")
        XCTAssertEqual(text("ending session", session: "logs", window: nil, pane: nil), "Agent is ending session logs")
    }
}
