import XCTest

@testable import VoiceMux

@MainActor
final class GhosttyRedrawSettleTests: XCTestCase {
    private let start = ContinuousClock.now
    private func at(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }

    func testOrdinaryOutputNeverHolds() {
        var settle = GhosttyRedrawSettle()
        settle.noteOutput(at: at(0))
        XCTAssertFalse(settle.isHolding)
        XCTAssertNil(settle.deadline)
        XCTAssertNil(settle.noteInput(at: at(5)))
    }

    func testAQuietWindowAfterTheRedrawEndsTheHold() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(40))
        settle.noteOutput(at: at(90))
        XCTAssertNil(settle.expire(at: at(200)), "output 110 ms ago isn't quiet yet")
        XCTAssertEqual(settle.deadline, at(90) + GhosttyRedrawSettle.quietWindow)

        let summary = settle.expire(at: at(210))
        XCTAssertEqual(summary, .init(cause: .resize, ending: .quiet, duration: .milliseconds(210), outputs: 2))
        XCTAssertFalse(settle.isHolding)
        XCTAssertNil(settle.deadline)
    }

    func testOutputThatNeverGoesQuietEndsAtTheCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        for ms in stride(from: 50, through: 450, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.cap)
        XCTAssertNil(settle.expire(at: at(499)))
        XCTAssertEqual(settle.expire(at: at(500))?.ending, .cap)
    }

    func testInputEndsTheHoldAtOnce() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(10))
        XCTAssertEqual(settle.noteInput(at: at(30))?.ending, .input)
        XCTAssertFalse(settle.isHolding)
    }

    /// A second resize while holding keeps the first frame and the first start, so the cap still bounds the
    /// whole hold, but waits for quiet from the new resize.
    func testAnotherResizeWhileHoldingExtendsTheQuietWindowNotTheCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        XCTAssertFalse(settle.begin(.resize, at: at(100)), "already holding; the frame held stays")
        XCTAssertNil(settle.expire(at: at(200)))
        let summary = settle.expire(at: at(220))
        XCTAssertEqual(summary?.ending, .quiet)
        XCTAssertEqual(summary?.cause, .paneSwitch)
        XCTAssertEqual(summary?.duration, .milliseconds(220))

        settle.begin(.resize, at: at(300))
        for ms in stride(from: 350, through: 900, by: 50) { _ = settle.begin(.resize, at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(300) + GhosttyRedrawSettle.cap)
    }
}
