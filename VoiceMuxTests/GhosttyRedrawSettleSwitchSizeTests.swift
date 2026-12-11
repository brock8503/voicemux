import XCTest

@testable import VoiceMux

/// A switch's hold over a pane whose program won't reprint for a new size (a shell), when tmux is yet to widen the
/// pane for the switch.
final class GhosttyRedrawSettleSwitchSizeTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    /// A switch that widens a shell's pane over a slow link (a phone's): the app shows the pane at once, and tmux's
    /// size for it comes a round trip later. A shell won't reprint for it, so the hold doesn't wait for a reprint, but
    /// it waits for the size, whatever output comes first, and ends `placeDelay` after it. It ended on quiet at 120
    /// ms, showing the pane before the size came and Ghostty rewrapped its rows.
    func testAHoldAwaitingItsSizeEndsOnlyOnceSized() {
        var settle = GhosttyRedrawSettle()
        XCTAssertTrue(settle.begin(.paneSwitch, at: at(0), awaitsSize: true))
        XCTAssertNil(settle.expire(at: at(120)), "quiet from its start")
        settle.noteOutput(at: at(200))
        XCTAssertNil(settle.expire(at: at(500)), "its short cap")
        XCTAssertTrue(settle.noteSwitchSize(at: at(600)))
        XCTAssertEqual(settle.deadline, at(650))
        XCTAssertNil(settle.expire(at: at(649)))
        let summary = settle.expire(at: at(650))
        XCTAssertEqual(summary?.ending, .sized)
        XCTAssertEqual(summary?.awaitedResizeReprint, false)
    }

    /// A size that never comes ends the hold after `switchOutputWait`, as for a program that reprints, and the next
    /// switch, which awaits no size, ends on quiet again.
    func testAHoldWhoseSizeNeverComesEndsAfterTheWait() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsSize: true)
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.switchOutputWait)
        XCTAssertNil(settle.expire(at: at(999)))
        XCTAssertEqual(settle.expire(at: at(1000))?.ending, .cap)

        settle.begin(.paneSwitch, at: at(2000))
        XCTAssertEqual(settle.deadline, at(2120))
    }

    /// The pane's program turns out to reprint (tmux's size comes with a `rearm` that says so): the hold waits for
    /// the reprint from there, as one that awaited it from the start does.
    func testAHoldAwaitingItsSizeWaitsForAReprintTheSizeTurnsOutToBring() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsSize: true)
        XCTAssertTrue(settle.rearm(at: at(600), switchAwaitsReprint: true))
        XCTAssertEqual(settle.deadline, at(600) + GhosttyRedrawSettle.switchOutputWait)
    }
}
