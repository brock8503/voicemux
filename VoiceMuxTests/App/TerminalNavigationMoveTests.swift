import XCTest
@testable import VoiceMux

/// A pane's Move takes W:P, tmux's window and pane numbers, and joins the pane beside that one.
final class TerminalNavigationMoveTests: XCTestCase {
    private let window8 = UUID()
    private let window10 = UUID()
    private let pane8x0 = UUID()
    private let pane10x0 = UUID()
    private let pane10x1 = UUID()

    private var windows: [TerminalNavigationWindow] {
        [
            TerminalNavigationWindow(id: window8, name: "build", paneCount: 1, isCurrent: false, index: 8),
            TerminalNavigationWindow(id: window10, name: "editor", paneCount: 2, isCurrent: true, index: 10),
        ]
    }

    private func panes(_ windowID: UUID) -> [TerminalNavigationPane] {
        func pane(_ id: UUID, _ index: Int) -> TerminalNavigationPane {
            TerminalNavigationPane(id: id, title: "zsh", detail: "~", isCurrent: index == 0, index: index)
        }
        switch windowID {
        case window8: return [pane(pane8x0, 0)]
        case window10: return [pane(pane10x0, 0), pane(pane10x1, 1)]
        default: return []
        }
    }

    private func target(_ text: String) -> TerminalNavigationPaneMoveTarget? {
        TerminalNavigationMove.paneTarget(text, moving: pane10x1, windows: windows, panes: panes)
    }

    func testPaneAddressAcceptsColonOrDot() {
        for text in ["3:1", "3.1", " 3:1 "] {
            let address = TerminalNavigationMove.paneAddress(text)
            XCTAssertEqual(address?.window, 3, text)
            XCTAssertEqual(address?.pane, 1, text)
        }
        for text in ["3", "3:", ":1", "a:1", "-1:0", "3:1:2"] {
            XCTAssertNil(TerminalNavigationMove.paneAddress(text), text)
        }
    }

    func testPaneTargetMustExist() {
        XCTAssertNil(target("9:0"), "no window 9")
        XCTAssertNil(target("8:5"), "no pane 5 in window 8")
    }

    func testPaneTargetIsNeverItself() {
        XCTAssertNil(target("10:1"), "a pane can't join itself")
        XCTAssertEqual(target("10:0"), TerminalNavigationPaneMoveTarget(windowID: window10, paneID: pane10x0))
        XCTAssertEqual(target("8:0"), TerminalNavigationPaneMoveTarget(windowID: window8, paneID: pane8x0))
    }

    /// Move stays off, in its place, while there is no other pane to join.
    func testMoveIsOffWithNoOtherPane() {
        XCTAssertTrue(TerminalNavigationMove.canMove(pane10x1, windows: windows, panes: panes))
        let alone = [TerminalNavigationWindow(id: window8, name: "build", paneCount: 1, isCurrent: true, index: 8)]
        XCTAssertFalse(TerminalNavigationMove.canMove(pane8x0, windows: alone, panes: panes), "one window of one pane")
        XCTAssertFalse(TerminalNavigationMove.canMove(pane8x0, windows: [], panes: panes), "no windows")
    }

    private func layout(_ layout: [UUID: [UUID]]) -> (UUID) -> [TerminalNavigationPane] {
        { windowID in
            (layout[windowID] ?? []).enumerated().map { index, id in
                TerminalNavigationPane(id: id, title: "zsh", detail: "~", isCurrent: false, index: index)
            }
        }
    }

    /// After Move, the menu shows the target window's panes: the moved pane's grid there once it arrives, even late;
    /// its grid in its own window again as soon as tmux refuses; and after the long wait, nothing more.
    func testAPendingMoveOpensTheGridReturnsOrGivesUp() {
        let pending = TerminalNavigationPendingPaneMove(
            paneID: pane10x1, sourceWindowID: window10, targetWindowID: window8, failuresAtRequest: 2
        )
        func step(failures: Int = 2, expired: Bool = false, _ panes: [UUID: [UUID]]) -> TerminalNavigationMove.PendingStep {
            TerminalNavigationMove.pendingStep(pending, failures: failures, isExpired: expired, panes: layout(panes))
        }
        let before = [window8: [pane8x0], window10: [pane10x0, pane10x1]]
        let after = [window8: [pane8x0, pane10x1], window10: [pane10x0]]
        XCTAssertEqual(step(before), .wait, "tmux hasn't answered yet")
        XCTAssertEqual(step(after), .openGrid)
        XCTAssertEqual(step(failures: 3, before), .returnToSource, "tmux refused: back where Move came from, at once")
        XCTAssertEqual(step(expired: true, after), .openGrid, "a late arrival still opens the grid")
        XCTAssertEqual(step(expired: true, before), .giveUp, "neither arrived nor refused: stop waiting")
    }

    /// The menu never shows a pane's grid in a window the pane has left: it follows the pane, or falls back to the
    /// window's panes when the pane is gone.
    func testAGridFollowsItsPaneOrFallsBackToItsWindowsPanes() {
        let grid = TerminalNavigationMenuLevel.pane(windowID: window10, paneID: pane10x1)
        let home = layout([window8: [pane8x0], window10: [pane10x0, pane10x1]])
        XCTAssertNil(TerminalNavigationMove.correctedLevel(grid, windows: windows, panes: home))
        let moved = layout([window8: [pane8x0, pane10x1], window10: [pane10x0]])
        XCTAssertEqual(
            TerminalNavigationMove.correctedLevel(grid, windows: windows, panes: moved),
            .pane(windowID: window8, paneID: pane10x1)
        )
        let gone = layout([window8: [pane8x0], window10: [pane10x0]])
        XCTAssertEqual(TerminalNavigationMove.correctedLevel(grid, windows: windows, panes: gone), .panes(windowID: window10))
        XCTAssertNil(TerminalNavigationMove.correctedLevel(.panes(windowID: window8), windows: windows, panes: gone))
    }

    /// Closing a window's last pane from its grid takes the window with it: the menu goes to the windows, not to a
    /// pane list whose Split has no window to split.
    func testClosingAWindowsLastPaneGoesToTheWindows() {
        let grid = TerminalNavigationMenuLevel.pane(windowID: window10, paneID: pane10x1)
        let windowGone = threeWindows.filter { $0.id != window10 }
        let panes = layout([window8: [pane8x0]])
        XCTAssertEqual(TerminalNavigationMove.correctedLevel(grid, windows: windowGone, panes: panes), .windows)
        XCTAssertEqual(
            TerminalNavigationMove.correctedLevel(.panes(windowID: window10), windows: windowGone, panes: panes), .windows
        )
    }

    // MARK: Window Move

    private let window9 = UUID()

    private var threeWindows: [TerminalNavigationWindow] {
        [
            TerminalNavigationWindow(id: window8, name: "zsh", paneCount: 1, isCurrent: false, index: 8),
            TerminalNavigationWindow(id: window9, name: "build", paneCount: 1, isCurrent: false, index: 9),
            TerminalNavigationWindow(id: window10, name: "editor", paneCount: 2, isCurrent: true, index: 10),
        ]
    }

    private func windowTarget(_ text: String, windows: [TerminalNavigationWindow]? = nil) -> TerminalNavigationWindowMove? {
        TerminalNavigationMove.windowTarget(text, moving: window10, windows: windows ?? threeWindows)
    }

    func testWindowIndexTakesDigitsOnly() {
        XCTAssertEqual(TerminalNavigationMove.windowIndex("4"), 4)
        XCTAssertEqual(TerminalNavigationMove.windowIndex(" 12 "), 12)
        for text in ["", " ", "x", "-1", "1.5", "3:0", "+2"] {
            XCTAssertNil(TerminalNavigationMove.windowIndex(text), text)
        }
    }

    func testWindowTargetMovesToAFreeIndex() {
        XCTAssertEqual(windowTarget("4"), .toIndex(4))
    }

    func testWindowTargetSwapsWithATakenIndex() {
        XCTAssertEqual(windowTarget("8"), .swap(with: window8))
    }

    func testWindowTargetIsNeverItself() {
        for text in ["10", "", "x", "-1"] {
            XCTAssertNil(windowTarget(text), text)
        }
        let unnumbered = [TerminalNavigationWindow(id: window10, name: "editor", paneCount: 2, isCurrent: true)]
        XCTAssertNil(windowTarget("4", windows: unnumbered), "a window whose own number isn't known doesn't move")
    }

    /// A window's grid, its layouts, or its pane list falls back to the windows once the window is gone.
    func testAWindowsGridFallsBackToTheWindowsWhenItIsGone() {
        let panes = layout([:])
        let levels: [TerminalNavigationMenuLevel] = [
            .window(windowID: window10), .layout(windowID: window10), .panes(windowID: window10),
        ]
        for level in levels {
            XCTAssertNil(TerminalNavigationMove.correctedLevel(level, windows: threeWindows, panes: panes), "\(level)")
            let gone = threeWindows.filter { $0.id != window10 }
            XCTAssertEqual(TerminalNavigationMove.correctedLevel(level, windows: gone, panes: panes), .windows, "\(level)")
        }
    }

    func testTheWindowGridsLevelsGoBackUpOneLevel() {
        XCTAssertEqual(TerminalNavigationMenuLevel.window(windowID: window10).parent, .windows)
        XCTAssertEqual(TerminalNavigationMenuLevel.layout(windowID: window10).parent, .window(windowID: window10))
    }
}
