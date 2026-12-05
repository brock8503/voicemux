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

    func testTheFlagOffUsesFactorOne() {
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 2.5, enabled: false), 1)
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 2.5, enabled: true), 2.5)
    }

    func testTheEffectiveFactorStaysInItsRange() {
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 9, enabled: true), 4)
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: 0.2, enabled: true), 1)
        XCTAssertEqual(TmuxClientSizePolicy.effectiveFactor(setting: .infinity, enabled: true), 1)
    }

    /// Shipping builds keep today's size until the scroll document can lay out the taller surface.
    func testTheTallScreenIsOffUnlessALaunchTurnsItOn() {
        XCTAssertFalse(TmuxClientSizePolicy.tallScreenEnabled)
    }
}
