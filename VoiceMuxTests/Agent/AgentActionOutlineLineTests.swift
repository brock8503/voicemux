import XCTest
@testable import VoiceMux

/// The user, 2026-12-17: the agent's own outlines (typing, reading a pane, a window) are blue, "the same size as
/// the yellow. All the way to the edge." An action's line is drawn on the viewport as an approval's is.
@MainActor final class AgentActionOutlineLineTests: XCTestCase {
    private let surface = UUID()
    private let other = UUID()

    func testAnActionOnAPaneDrawsItsLineOnTheViewportInItsOwnStyle() {
        let lines = AgentApprovalOutlineStroke.lines(
            highlights: [action("a1", .pane("%1"))], panes: ["%1": surface], wholeWindow: false
        )
        XCTAssertEqual(lines, [AgentApprovalOutlineStroke.Line(surface: surface, style: .action)])
        XCTAssertTrue(AgentOutline(place: .pane("%1"), highlight: action("a1", .pane("%1"))).drawsLineOnViewport)
    }

    func testAnApprovalOnAPaneTakesItsLineFromAnAction() {
        let lines = AgentApprovalOutlineStroke.lines(
            highlights: [action("a1", .pane("%1")), approval("t1", .pane("%1")), action("a2", .pane("%2"))],
            panes: ["%1": surface, "%2": other], wholeWindow: false
        )
        XCTAssertEqual(lines, [
            AgentApprovalOutlineStroke.Line(surface: surface, style: .approval),
            AgentApprovalOutlineStroke.Line(surface: other, style: .action)
        ])
    }

    func testAPaneNotOnScreenDrawsNoLine() {
        let lines = AgentApprovalOutlineStroke.lines(
            highlights: [action("a1", .pane("%9"))], panes: [:], wholeWindow: false
        )
        XCTAssertEqual(lines, [])
    }

    func testAnActionOnTheShownWindowOutlinesAllOfIt() {
        let window = action("a1", .window("@1"), verb: "new window", windowKey: "1")
        let outlines = AgentOutline.outlines(for: [window], regions: ["action:a1": .shownWindow])
        XCTAssertEqual(outlines.map(\.place), [.shownWindow])
        XCTAssertTrue(outlines[0].drawsLineOnViewport)
        XCTAssertEqual(outlines[0].accessibilityIdentifier, "agent.highlight.window.1")
        let lines = AgentApprovalOutlineStroke.lines(highlights: [window], panes: [:], wholeWindow: true)
        XCTAssertEqual(lines, [AgentApprovalOutlineStroke.Line(surface: nil, style: .action)])
    }

    func testAnActionOnAWindowTheTerminalCantPlaceKeepsItsTab() {
        let window = action("a1", .window("@1"), verb: "new window", windowKey: "1")
        let outlines = AgentOutline.outlines(for: [window], regions: [:])
        XCTAssertEqual(outlines.map(\.place), [.windowTab])
        XCTAssertFalse(outlines[0].drawsLineOnViewport)
    }

    func testAnApprovalOnTheShownWindowKeepsItsColour() {
        let lines = AgentApprovalOutlineStroke.lines(
            highlights: [approval("t1", .window("@1"))], panes: [:], wholeWindow: true
        )
        XCTAssertEqual(lines, [AgentApprovalOutlineStroke.Line(surface: nil, style: .approval)])
    }

    func testTheVoiceScreenStillOutlinesTheWindowsButtonForAnActionOnTheShownWindow() {
        let window = action("a1", .window("@1"), verb: "new window", windowKey: "1")
        let shown = AgentOutline(place: .shownWindow, highlight: window)
        XCTAssertEqual(AgentOutline.windowTab(in: [shown]), AgentOutline(place: .windowTab, highlight: window))
        let approvalWindow = AgentOutline(place: .shownWindow, highlight: approval("t1", .window("@1")))
        XCTAssertNil(AgentOutline.windowTab(in: [approvalWindow]), "an approval on the window isn't a tab")
    }

    func testAnActionsOutlineIsCyanNotTheFocusAccentYellowOrRed() {
        XCTAssertEqual(AgentHighlight.paletteIndex(.action), 6)
        XCTAssertEqual(AgentHighlight.paletteIndex(.approval), 3)
        XCTAssertNotEqual(AgentHighlight.paletteIndex(.action), AgentAccent.paletteIndex)
        XCTAssertNotEqual(AgentHighlight.paletteIndex(.action), 1)
    }

    private func action(
        _ id: String, _ target: AgentApprovalTarget?, verb: String = "reading", windowKey: String? = nil
    ) -> AgentHighlight {
        AgentHighlight(
            id: AgentHighlight.actionID(id), target: target, style: .action, label: verb, windowKey: windowKey
        )
    }

    private func approval(_ id: String, _ target: AgentApprovalTarget) -> AgentHighlight {
        AgentHighlight(
            id: AgentHighlight.approvalID(id), target: target, style: .approval, label: AgentHighlight.approvalLabel
        )
    }
}
