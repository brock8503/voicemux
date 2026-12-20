import UIKit
import XCTest
@testable import VoiceMux

/// The terminal's viewport around the composer and the keyboard with the pane scrolled up, each step followed by the
/// layout checker (was TerminalViewportComposerMatrixUITests, and TerminalComposerMatrixUITests' own-cursor test).
/// The simulated server has two panes, 600 lines of history and a spinner redrawing 12 times a second, and follows
/// the client's size, so a resize would show in the log. In process, the checks are `LayoutAppProbe`'s.
@MainActor
final class TerminalViewportComposerMatrixAppTests: XCTestCase {
    private typealias Layout = LayoutAppProbe

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    /// Opening the composer while scrolled up moves the viewport once at most, and its keyboard once at most.
    func testOpeningTheComposerWhileScrolledUpMovesOnce() {
        launchScrolledUpPanes()
        var mark = Layout.mark()
        ComposerAppSteps.open()
        check("composer_open_scrolled_up", mark, composerOpen: true, keyboardUp: false, atBottom: false, moves: 1)
        mark = Layout.mark()
        ComposerAppSteps.focus()
        check("composer_keyboard_up_scrolled_up", mark, composerOpen: true, keyboardUp: true, atBottom: false, moves: 1)
    }

    /// The terminal's own keyboard sends a scrolled-up pane to its cursor in one move. Scrolled up again, the rows
    /// the user scrolled to stay at the top while the composer and its keyboard rise, and nothing after it moves
    /// the viewport at all.
    func testTheScrolledUpTopRowsStayPutAsTheKeyboardAndComposerRise() {
        launchScrolledUpPanes()
        var mark = Layout.mark()
        KeyboardAppProbe.show()
        check("keyboard_up_scrolled_up", mark, composerOpen: false, keyboardUp: true, atBottom: true, moves: 1)

        KeyboardAppProbe.hide()
        scrollPaneUp()
        guard let before = Layout.rows() else { return XCTFail("no rows probe") }
        mark = Layout.mark()
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        check("composer_up_scrolled_up", mark, composerOpen: true, keyboardUp: true, atBottom: false, moves: 1)
        let composerUp = Layout.rows()
        XCTAssertEqual(composerUp?.rows, before.rows,
            "the composer moved the top rows: \(before) -> \(composerUp.map(\.description) ?? "-")")

        mark = Layout.mark()
        ComposerAppSteps.dragGrabber()
        XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 5), "the grabber left the keyboard up")
        check("composer_keyboard_down_scrolled_up", mark, composerOpen: true, keyboardUp: false, atBottom: false)
        mark = Layout.mark()
        ComposerAppSteps.focus()
        check("composer_keyboard_up_again_scrolled_up", mark, composerOpen: true, keyboardUp: true, atBottom: false)
        mark = Layout.mark()
        ComposerAppSteps.type("first line\nsecond line")
        XCTAssertEqual(ComposerAppSteps.text, "first line\nsecond line")
        check("typed_two_lines_scrolled_up", mark, composerOpen: true, keyboardUp: true, atBottom: false)
        XCTAssertEqual(Layout.rows()?.rows, before.rows, "the keyboard steps and typing moved the top rows")
    }

    /// With the composer up, ↓ shows the bottom and stays there: no `redraw.place` or `anchor.*` follows.
    func testTheJumpToBottomWithTheComposerUpStaysAtTheBottom() {
        launchScrolledUpPanes()
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        AppHarness.spin(timeout: 1)
        let mark = Layout.mark()
        XCTAssertTrue(TouchDriver.tap("terminal.scrollToBottom", timeout: 3), "↓ went away when the composer came up")
        // The snap-back in the user's video came 0.7 s after the bottom showed.
        AppHarness.spin(timeout: 2)
        check("jump_to_bottom_composer_up", mark, composerOpen: true, keyboardUp: true, atBottom: true, moves: 1,
              snapBack: true)
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 2),
            "↓ stayed after the jump to the bottom: \(Layout.rows().map(\.description) ?? "-")"
        )
    }

    /// With the composer up, dragging the pane to its end lands on its last row and ↓ goes.
    func testADragToTheEndWithTheComposerUpReachesTheBottom() {
        launchScrolledUpPanes()
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        AppHarness.spin(timeout: 1)
        let mark = Layout.mark()
        dragToTheEnd()
        check("drag_to_end_composer_up", mark, composerOpen: true, keyboardUp: true, atBottom: true, moves: nil)
        XCTAssertTrue(
            AXDriver.waitForAbsence("terminal.scrollToBottom", timeout: 2),
            "↓ stayed after a drag to the end: \(Layout.rows().map(\.description) ?? "-")"
        )
    }

    /// A program that hides the terminal's cursor and draws its own input line: its lowest drawn row clears the
    /// keyboard and the composer, as a cursor's would.
    func testAProgramThatDrawsItsOwnCursorKeepsItsBottomRowsAboveTheKeyboard() {
        launchForLayout(scrollback: 100, redraw: "ink_live=6,ink_stream=1,ink_hidden_cursor", panes: [0])
        var mark = Layout.mark()
        KeyboardAppProbe.show()
        check("keyboard_up_own_cursor", mark, composerOpen: false, keyboardUp: true, atBottom: true, moves: nil)
        KeyboardAppProbe.hide()
        mark = Layout.mark()
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        // The pane runs Claude Code, not a shell, so the composer's row lists no shell history key.
        check("composer_up_own_cursor", mark, composerOpen: true, keyboardUp: true, atBottom: true, moves: nil,
              historyKey: false)
    }

    // MARK: Helpers

    private func check(
        _ step: String, _ mark: LayoutMark, composerOpen: Bool, keyboardUp: Bool, atBottom: Bool, moves: Int? = 0,
        snapBack: Bool = false, historyKey: Bool = true, line: UInt = #line
    ) {
        Layout.assertInvariants(
            after: step, since: mark,
            expect: LayoutExpectations(
                composerOpen: composerOpen, keyboardUp: keyboardUp, terminalAtBottom: atBottom,
                allowedViewportMoves: moves, forbidsSnapBack: snapBack, requiresHistoryKey: historyKey
            ),
            in: self, line: line
        )
    }

    /// `launchSimulatedTerminalForLayout`: a pane following the client's size, a shell history, the keyboard down.
    private func launchForLayout(scrollback: Int, redraw: String, panes: [Int]) {
        let paneList = panes.map(String.init).joined(separator: ",")
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":["# + paneList + #"]}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": redraw,
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "\(scrollback)",
            "VOICEMUX_UI_TEST_SHELL_HISTORY": ["ls", "git status"].joined(separator: "\u{1e}")
        ])
        AppHarness.root?.endEditing(true)
        KeyboardAppProbe.waitForUp(false, timeout: 3)
        AppHarness.spin(timeout: 3)
        for probe in ["terminal.log.events", "terminal.pane.rows", "terminal.pane.document",
            "terminal.keyboard.continuity"] {
            XCTAssertNotNil(AXDriver.waitFor(probe, timeout: 5), "no \(probe) probe")
        }
    }

    /// The two-pane spinner session, keyboard down, pane 0 scrolled up so ↓ shows.
    private func launchScrolledUpPanes() {
        launchForLayout(scrollback: 600, redraw: "spinner_fps=12", panes: [0, 1])
        scrollPaneUp()
    }

    /// Up to three press-drags down the middle of the focused pane, 30% to 80% of the screen's height, until the
    /// pane leaves its bottom; then waits for ↓.
    private func scrollPaneUp(line: UInt = #line) {
        guard let screen = Layout.frame("terminal.screen") else { return XCTFail("no terminal screen", line: line) }
        let paneX = focusedPaneMidX()
        for _ in 0..<3 {
            FingerAppDriver.drag(
                from: CGPoint(x: paneX, y: screen.minY + screen.height * 0.3),
                to: CGPoint(x: paneX, y: screen.minY + screen.height * 0.8), press: 0.05, duration: 0.4
            )
            if AppHarness.spin(timeout: 5, until: { Layout.rows()?.isAtBottom == false }) { break }
        }
        XCTAssertNotNil(AXDriver.waitFor("terminal.scrollToBottom", timeout: 5),
            "scrolling up did not show ↓", line: line)
        Layout.assertTrait("terminal.scrollToBottom", .button, "a button", line: line)
        // XCUITest reads once the app is idle: wait out the drag's coast, until the viewport makes no move for 0.5 s.
        var sets = Layout.rows()?.sets
        AppHarness.spin(timeout: 5) {
            AppHarness.spin(timeout: 0.5)
            let now = Layout.rows()?.sets
            defer { sets = now }
            return now == sets
        }
        XCTAssertEqual(Layout.rows()?.isAtBottom, false, "the drags didn't scroll the pane up", line: line)
    }

    /// The middle of the focused pane across the screen, from `terminal.pane.document`'s `surfaceX` and `width`.
    private func focusedPaneMidX() -> CGFloat {
        let screen = Layout.frame("terminal.screen") ?? .zero
        guard let document = Layout.value("terminal.pane.document").flatMap(PaneDocumentProbe.init),
              let width = document["width"]
        else { return screen.midX }
        return screen.minX + CGFloat(document["surfaceX"] ?? 0) + CGFloat(width) / 2
    }

    /// Fast drags up the focused pane above the composer until one moves the pane no further (at most 12).
    private func dragToTheEnd() {
        let composerTop = Layout.frame("terminal.composer.bounds")?.minY ?? 0
        XCTAssertGreaterThan(composerTop, 200, "no room above the composer to drag in")
        let paneX = focusedPaneMidX()
        var previous = Layout.rows()?.offset
        for _ in 0..<12 {
            FingerAppDriver.fling(
                from: CGPoint(x: paneX, y: composerTop - 40), to: CGPoint(x: paneX, y: 120), duration: 0.15
            )
            AppHarness.spin(timeout: 1.5)
            let next = Layout.rows()?.offset
            if next == previous { return }
            previous = next
        }
    }
}
