import XCTest
@testable import VoiceMux

/// L199: the outline on the windows button goes where that button shows. The terminal draws it only while its
/// own top row shows, and hands it to the agent's sheet, whose voice screen draws it on its copy of the row.
@MainActor final class AgentWindowOutlineTests: XCTestCase {
    private let pane = AgentOutline(
        place: .pane("%0"),
        highlight: AgentHighlight(id: "r1", target: .pane("%0"), style: .action, label: "reading")
    )
    private let window = AgentOutline(
        place: .windowTab,
        highlight: AgentHighlight(
            id: "t1", target: .window("@1"), style: .approval, label: AgentHighlight.approvalLabel
        )
    )
    private let main = TerminalLocationTitle(session: "main", window: "editor", pane: "vim")

    func testTheTerminalDrawsNoWindowOutlineWhileItsTopRowIsHidden() {
        XCTAssertEqual(AgentOutline.onTerminal([pane, window], topRowOpacity: 0), [pane])
    }

    func testTheTerminalDrawsTheWindowOutlineOnceItsTopRowShows() {
        XCTAssertEqual(AgentOutline.onTerminal([pane, window], topRowOpacity: 0.4), [pane, window])
        XCTAssertEqual(AgentOutline.onTerminal([pane, window], topRowOpacity: 1), [pane, window])
    }

    func testTheWindowOutlineIsTheOneOnTheWindowsButton() {
        XCTAssertEqual(AgentOutline.windowTab(in: [pane, window]), window)
        XCTAssertNil(AgentOutline.windowTab(in: [pane]))
    }

    func testTheBridgeHandsTheSheetTheShownScreensWindowOutline() {
        let bridge = TerminalLocationBridge()
        bridge.publish(owner: "a", location: main, opensPanes: true, windowOutline: window) { _ in }
        XCTAssertEqual(bridge.windowOutline, window)

        bridge.publish(owner: "a", location: main, opensPanes: true) { _ in }
        XCTAssertNil(bridge.windowOutline, "the outline outlived its highlight")
    }

    func testTheWindowOutlineGoesWithItsScreen() {
        let bridge = TerminalLocationBridge()
        bridge.publish(owner: "a", location: main, opensPanes: true, windowOutline: window) { _ in }
        bridge.withdraw(owner: "b")
        XCTAssertEqual(bridge.windowOutline, window, "another screen leaving took this one's outline")
        bridge.withdraw(owner: "a")
        XCTAssertNil(bridge.windowOutline)
    }
}
