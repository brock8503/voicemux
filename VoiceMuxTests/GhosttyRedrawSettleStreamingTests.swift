import XCTest

@testable import VoiceMux

/// A switch's hold over a pane whose program draws without pause (Ink streaming) and doesn't reprint for the size
/// tmux gives the pane: its output never goes quiet, so the hold ran to `burstCap` (3 s) over a pane already drawing
/// at its size. Once the size is in, output that keeps coming with no clear for `streamWindow` is the program's
/// frames at that size, not a reprint, and the hold ends (`streaming`).
final class GhosttyRedrawSettleStreamingTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    /// A switch hold awaiting the reprint, the size at 100 ms, then frames every 50 ms from 150 ms with no clear.
    private func streamingSwitch(through last: Int, clearAt: Int? = nil) -> GhosttyRedrawSettle {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.rearm(at: at(100))
        settle.noteProgramOutput(at: at(150))
        for time in stride(from: 200, through: last, by: 50) {
            if time == clearAt { settle.noteClear() }
            settle.noteOutput(at: at(time))
        }
        return settle
    }

    func testAStreamWithNoReprintEndsAfterTheStreamWindow() {
        XCTAssertEqual(GhosttyRedrawSettle.streamWindow, .milliseconds(500))
        let settle = streamingSwitch(through: 600)
        XCTAssertEqual(settle.deadline, at(650), "500 ms from the first frame at the size")
        var early = settle
        XCTAssertNil(early.expire(at: at(649)))
        var late = settle
        let summary = late.expire(at: at(650))
        XCTAssertEqual(summary?.ending, .streaming)
        XCTAssertEqual(summary?.cause, .paneSwitch)
    }

    /// The window's last frames can come after it: the hold ends at the frame that makes it a stream.
    func testAStreamEndsAtItsLastFrameWhenTheWindowPassedFirst() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.rearm(at: at(100))
        settle.noteProgramOutput(at: at(150))
        settle.noteOutput(at: at(250))
        settle.noteOutput(at: at(350))
        XCTAssertNil(settle.expire(at: at(450)), "frames 100 ms apart aren't quiet")
        settle.noteOutput(at: at(700))
        XCTAssertEqual(settle.expire(at: at(700))?.ending, .streaming)
    }

    /// The reprint's clear makes it a reprint: the hold waits for its end, quiet or the caps, as before.
    func testAClearInTheWindowWaitsForTheReprint() {
        var settle = streamingSwitch(through: 1000, clearAt: 300)
        XCTAssertNil(settle.expire(at: at(650)))
        XCTAssertNil(settle.expire(at: at(1000)))
    }

    /// Frames before tmux's size reaches the pane are drawn at the old size, and tell nothing.
    func testFramesBeforeTheSizeAreNotAStream() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteProgramOutput(at: at(50))
        for time in stride(from: 100, through: 900, by: 50) { settle.noteOutput(at: at(time)) }
        XCTAssertNil(settle.expire(at: at(900)))
    }

    /// A resize's hold, not a switch's, still runs to its caps over a stream.
    func testAResizeHoldOverAStreamIsUnchanged() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        for time in stride(from: 50, through: 1500, by: 50) { settle.noteOutput(at: at(time)) }
        XCTAssertNil(settle.expire(at: at(1500)))
    }
}
