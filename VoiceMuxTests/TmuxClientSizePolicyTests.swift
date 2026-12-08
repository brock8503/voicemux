import XCTest

@testable import VoiceMux

/// tmux's screen is taller than the one shown, so a live region taller than the screen redraws in place; on the
/// alternate screen it is the rows a full-screen program can show.
final class TmuxClientSizePolicyTests: XCTestCase {
    private typealias Size = TmuxSessionController.ClientSize

    func testFactorOneIsTheScreensOwnSize() {
        let policy = TmuxClientSizePolicy(visibleRows: 33, columns: 50, factor: 1)
        XCTAssertEqual(policy.clientSize, Size(cols: 50, rows: 33))
        XCTAssertFalse(policy.isTall)
    }

    func testTwoAndAHalfAtThirtyThreeRowsIsEightyThree() {
        let policy = TmuxClientSizePolicy(visibleRows: 33, columns: 50, factor: 2.5)
        XCTAssertEqual(policy.clientSize, Size(cols: 50, rows: 83))
        XCTAssertTrue(policy.isTall)
    }

    func testRowsRoundUpButNotForARoundingError() {
        XCTAssertEqual(TmuxClientSizePolicy(visibleRows: 10, columns: 50, factor: 1.1).rows, 11)
        XCTAssertEqual(TmuxClientSizePolicy(visibleRows: 17, columns: 106, factor: 2.5).rows, 43)
        XCTAssertEqual(TmuxClientSizePolicy(visibleRows: 20, columns: 50, factor: 4).rows, 80)
    }

    func testAFactorBelowOneIsTheScreensOwnSize() {
        XCTAssertEqual(TmuxClientSizePolicy(visibleRows: 33, columns: 50, factor: 0.5).rows, 33)
        XCTAssertEqual(TmuxClientSizePolicy(visibleRows: 33, columns: 50, factor: .nan).rows, 33)
    }

    func testTheAlternateScreenGetsItsRows() {
        let policy = TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 2.5, altRows: 30, focusedPaneOnAlternateScreen: true
        )
        XCTAssertEqual(policy.clientSize, Size(cols: 50, rows: 30))
        XCTAssertFalse(policy.isTall)
    }

    func testAltRowsAreUnusedOffTheAlternateScreen() {
        let policy = TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 2.5, altRows: 30, focusedPaneOnAlternateScreen: false
        )
        XCTAssertEqual(policy.rows, 83)
    }

    func testTheAlternateScreenWithoutAltRowsKeepsTheTallSize() {
        let policy = TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 2.5, altRows: nil, focusedPaneOnAlternateScreen: true
        )
        XCTAssertEqual(policy.rows, 83)
    }

    /// At today's size (the flag off, or a factor of 1) a full-screen program keeps today's rows.
    func testTheAlternateScreenAtTodaysSizeKeepsTodaysRows() {
        let policy = TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 1, altRows: 30, focusedPaneOnAlternateScreen: true
        )
        XCTAssertEqual(policy.clientSize, Size(cols: 50, rows: 33))
        XCTAssertFalse(policy.usesAltRows)
        XCTAssertTrue(TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 2.5, altRows: 30, focusedPaneOnAlternateScreen: true
        ).usesAltRows)
    }

    /// A split window (more than one pane shown) gets the rows shown; a zoomed or single-pane one the tall rows. The
    /// alternate screen's rows still apply in a split, as they are never more than the rows shown.
    /// The one exception to the keyboard never resizing tmux: with the keyboard up, a full-screen program gets the
    /// rows above it, the tall screen on or off. The shell's screen keeps its rows, keyboard or not.
    func testWithTheKeyboardUpAFullScreenProgramGetsTheRowsAboveIt() {
        for factor in [1.0, 2.5] {
            let program = TmuxClientSizePolicy(
                visibleRows: 33, columns: 50, factor: factor, altRows: 17, focusedPaneOnAlternateScreen: true,
                isKeyboardCovering: true
            )
            XCTAssertTrue(program.usesAltRows, "factor \(factor)")
            XCTAssertEqual(program.rows, 17, "factor \(factor)")
            let shell = TmuxClientSizePolicy(
                visibleRows: 33, columns: 50, factor: factor, altRows: 17, isKeyboardCovering: true
            )
            XCTAssertFalse(shell.usesAltRows, "factor \(factor)")
            XCTAssertEqual(shell.rows, factor > 1 ? 83 : 33, "the keyboard resized the shell's screen")
        }
    }

    func testASplitWindowGetsTheRowsShown() {
        let split = TmuxClientSizePolicy(visibleRows: 33, columns: 50, factor: 2.5, isSplit: true)
        XCTAssertEqual(split.clientSize, Size(cols: 50, rows: 33))
        XCTAssertFalse(split.isTall)
        XCTAssertEqual(TmuxClientSizePolicy(visibleRows: 33, columns: 50, factor: 2.5, isSplit: false).rows, 83)
        let vim = TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 2.5, altRows: 30, focusedPaneOnAlternateScreen: true, isSplit: true
        )
        XCTAssertEqual(vim.rows, 30)
        let today = TmuxClientSizePolicy(
            visibleRows: 33, columns: 50, factor: 1, altRows: 30, focusedPaneOnAlternateScreen: true, isSplit: true
        )
        XCTAssertEqual(today.rows, 33, "today's size changed in a split")
    }

    /// The alternate screen's rows end above the toolbar's keys: whole rows from tmux's first row, the grid's shift
    /// below the terminal's top, down to the keys a padding below the terminal's bottom.
    func testAltRowsEndAboveTheToolbarsKeys() {
        func altRows(_ height: Double, shift: Double, visible: UInt32 = 33) -> UInt32? {
            TmuxClientSizePolicy.altRows(
                viewportHeight: height, cellHeight: 20, gridShift: shift, toolbarTopPadding: 4, visibleRows: visible
            )
        }
        XCTAssertEqual(altRows(660, shift: 0), 33)
        XCTAssertEqual(altRows(660, shift: 4), 33)
        XCTAssertEqual(altRows(660, shift: 10), 32, "a shifted grid's last row would end under the keys")
        XCTAssertEqual(altRows(675, shift: 0, visible: 33), 33, "never more than the rows shown")
        XCTAssertEqual(altRows(10, shift: 0, visible: 1), 1)
        XCTAssertNil(TmuxClientSizePolicy.altRows(
            viewportHeight: 660, cellHeight: 0, gridShift: 0, toolbarTopPadding: 4, visibleRows: 33
        ))
    }

    func testTheFlagOffUsesFactorOne() {
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 2.5, enabled: false), 1)
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 2.5, enabled: true), 2.5)
    }

    func testTheEffectiveFactorStaysInItsRange() {
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 9, enabled: true), 4)
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 0.2, enabled: true), 1)
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: .infinity, enabled: true), 1)
    }

    /// The tall screen is on in every build; a DEBUG launch with `VOICEMUX_TALL_SCREEN=0` turns it off.
    func testTheTallScreenIsOnUnlessALaunchTurnsItOff() {
        XCTAssertTrue(TmuxClientSizePolicy.tallScreenEnabled)
        XCTAssertTrue(TmuxClientSizePolicy.isEnabled(launchValue: nil))
        XCTAssertTrue(TmuxClientSizePolicy.isEnabled(launchValue: "1"))
        XCTAssertFalse(TmuxClientSizePolicy.isEnabled(launchValue: "0"))
    }

    /// The terminal width widens the columns tmux gets; the rows stay the tall screen's.
    func testTheWidthWidensTheColumnsAndNotTheRows() {
        for (percent, columns) in [(100, 64), (110, 70), (150, 96), (200, 128)] as [(Int, UInt32)] {
            let policy = TmuxClientSizePolicy(visibleRows: 33, columns: 64, factor: 2.5, widthPercent: percent)
            XCTAssertEqual(policy.clientSize, Size(cols: columns, rows: 83), "at \(percent)%")
            XCTAssertEqual(policy.columns, 64, "the screen's columns changed at \(percent)%")
        }
    }

    func testWidenedColumnsRoundDown() {
        XCTAssertEqual(TmuxClientSizePolicy.widenedColumns(50, percent: 140), 70)
        XCTAssertEqual(TmuxClientSizePolicy.widenedColumns(63, percent: 130), 81)
        XCTAssertEqual(TmuxClientSizePolicy.widenedColumns(45, percent: 110), 49)
    }
}
