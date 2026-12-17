import XCTest
@testable import VoiceMux

/// Which part of the location title is tinted while the menu shows a level: the part whose own menu that level is,
/// so Back from a part's menu tints the part one level up.
final class TerminalNavigationTitlePartTests: XCTestCase {
    private let serverID = UUID()
    private let currentWindowID = UUID()

    private func tinted(
        _ level: TerminalNavigationMenuLevel,
        openedFrom source: GhosttyLocationTitlePart?,
        sourceLevel: TerminalNavigationMenuLevel?
    ) -> GhosttyLocationTitlePart? {
        level.titlePart(keeping: source, openedAt: sourceLevel, currentWindowID: currentWindowID)
    }

    func testBackFromThePanePartTintsTheWindowThenTheSessionThenNothing() {
        let panes = TerminalNavigationMenuLevel.panes(windowID: currentWindowID)
        XCTAssertEqual(tinted(panes, openedFrom: .pane, sourceLevel: panes), .pane)
        XCTAssertEqual(tinted(.windows, openedFrom: .pane, sourceLevel: panes), .window)
        XCTAssertEqual(tinted(.sessions(serverID), openedFrom: .pane, sourceLevel: panes), .session)
        XCTAssertNil(tinted(.servers, openedFrom: .pane, sourceLevel: panes))
    }

    func testBackFromTheWindowPartTintsTheSession() {
        XCTAssertEqual(tinted(.windows, openedFrom: .window, sourceLevel: .windows), .window)
        XCTAssertEqual(tinted(.sessions(serverID), openedFrom: .window, sourceLevel: .windows), .session)
    }

    func testTheNavigationButtonsOwnLevelTintsNoPart() {
        XCTAssertEqual(tinted(.windows, openedFrom: .menu, sourceLevel: .windows), .menu)
        XCTAssertEqual(tinted(.sessions(serverID), openedFrom: .menu, sourceLevel: .windows), .session)
    }

    func testHistoryKeepsTheButtonsTintAndAWindowsEditFromItTintsTheWindow() {
        let window = TerminalNavigationMenuLevel.window(windowID: currentWindowID)
        XCTAssertEqual(tinted(.history, openedFrom: .menu, sourceLevel: .history), .menu)
        XCTAssertEqual(tinted(window, openedFrom: .menu, sourceLevel: .history), .window)
        XCTAssertEqual(tinted(.windows, openedFrom: .menu, sourceLevel: .history), .window)
    }

    func testAnotherWindowsPanesTintNoPart() {
        let other = TerminalNavigationMenuLevel.panes(windowID: UUID())
        XCTAssertNil(tinted(other, openedFrom: .window, sourceLevel: .windows))
    }

    /// The title names the window on screen, so another window's actions or layouts, opened by Edit from the
    /// windows or from History, tint no part.
    func testAnotherWindowsGridTintsNoPart() {
        let other = UUID()
        XCTAssertNil(tinted(.window(windowID: other), openedFrom: .menu, sourceLevel: .history))
        XCTAssertNil(tinted(.window(windowID: other), openedFrom: .window, sourceLevel: .windows))
        XCTAssertNil(tinted(.layout(windowID: other), openedFrom: .window, sourceLevel: .windows))
        XCTAssertEqual(tinted(.layout(windowID: currentWindowID), openedFrom: .window, sourceLevel: .windows), .window)
    }

    func testAnEditLevelTintsThePartItBelongsTo() {
        XCTAssertEqual(tinted(.window(windowID: currentWindowID), openedFrom: .pane, sourceLevel: nil), .window)
        XCTAssertEqual(
            tinted(.pane(windowID: currentWindowID, paneID: UUID()), openedFrom: .window, sourceLevel: .windows),
            .pane
        )
    }
}
