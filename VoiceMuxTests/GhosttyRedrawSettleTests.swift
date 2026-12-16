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
        XCTAssertEqual(summary, .init(
            cause: .resize, ending: .quiet, duration: .milliseconds(210), outputs: 2, firstOutput: .milliseconds(40),
            start: at(0), awaitedResizeReprint: true
        ))
        XCTAssertFalse(settle.isHolding)
        XCTAssertNil(settle.deadline)
    }

    func testOutputThatNeverGoesQuietEndsAtTheCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        for ms in stride(from: 50, through: 450, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.shortCap)
        XCTAssertNil(settle.expire(at: at(499)))
        XCTAssertEqual(settle.expire(at: at(500))?.ending, .cap)
    }

    /// The time to the first output counts from the hold's start, and a hold no output reached has none.
    func testTheFirstOutputIsTimedFromTheHoldsStart() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.begin(.resize, at: at(60))
        settle.noteOutput(at: at(150))
        settle.noteOutput(at: at(170))
        XCTAssertEqual(settle.expire(at: at(400))?.firstOutput, .milliseconds(150))

        settle.begin(.paneSwitch, at: at(1000))
        let quiet = settle.expire(at: at(1200))
        XCTAssertEqual(quiet?.outputs, 0)
        XCTAssertNil(quiet?.firstOutput)
    }

    // MARK: Awaiting tmux's layout (plan Task 5.2)

    /// A hold from a client size the app sent waits for tmux's layout at that size: until it reaches the pane, the
    /// surface is still the old size, cropped in the new view, so neither the first-output wait nor quiet output
    /// (frames at the old size) lets the frame go. Once the size arrives it waits for the reprint as any resize does.
    func testAHoldFromASizeSentOutlastsTheOutputWaitUntilTheLayoutArrives() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0), awaitsLayout: true)
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.layoutWait)
        XCTAssertNil(settle.expire(at: at(700)), "the first-output wait ended a hold still awaiting tmux's layout")
        settle.noteOutput(at: at(750))
        XCTAssertNil(settle.expire(at: at(950)), "old-size output going quiet ended the hold")

        settle.rearm(at: at(960))
        XCTAssertEqual(settle.deadline, at(960) + GhosttyRedrawSettle.firstOutputWait)
        settle.noteOutput(at: at(1100))
        XCTAssertEqual(settle.expire(at: at(1220))?.ending, .quiet)
    }

    /// A layout that never comes (another client holds the window's size) ends the hold `layoutWait` after the size
    /// was sent, named for it, not at the 2 s cap: tmux answers well within it when the size is ours.
    func testALayoutThatNeverComesEndsAfterTheLayoutWait() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0), awaitsLayout: true)
        for ms in stride(from: 100, through: 900, by: 300) { settle.noteOutput(at: at(ms)) }
        XCTAssertNil(settle.expire(at: at(999)))
        XCTAssertEqual(settle.expire(at: at(1000))?.ending, .awaitingLayout)
    }

    /// A size sent during a hold waits `layoutWait` from when it was sent, within the hold's cap.
    func testASizeSentDuringAHoldWaitsForItsLayoutFromThen() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.begin(.resize, at: at(500), awaitsLayout: true)
        XCTAssertEqual(settle.deadline, at(1500))
        XCTAssertEqual(settle.expire(at: at(1500))?.ending, .awaitingLayout)

        settle.begin(.resize, at: at(2000))
        settle.begin(.resize, at: at(3500), awaitsLayout: true)
        XCTAssertEqual(settle.deadline, at(2000) + GhosttyRedrawSettle.cap, "the cap still bounds the hold")
    }

    /// A size sent during a hold makes it await that size's layout too; typing still ends it at once.
    func testASizeSentDuringAHoldAwaitsItsLayoutAndInputStillEndsIt() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        XCTAssertFalse(settle.begin(.resize, at: at(100), awaitsLayout: true))
        XCTAssertNil(settle.expire(at: at(800)))
        XCTAssertEqual(settle.noteInput(at: at(900))?.ending, .input)
    }

    /// A hold for tmux's size alone (another client's, a split's) doesn't await a layout: it's already here.
    func testAHoldForTmuxsOwnSizeEndsWithoutOutputAsBefore() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        XCTAssertEqual(settle.expire(at: at(600))?.ending, .noOutput)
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

        settle.begin(.paneSwitch, at: at(300))
        for ms in stride(from: 350, through: 900, by: 50) { _ = settle.begin(.resize, at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(300) + GhosttyRedrawSettle.shortCap)
    }

    /// Going to the background ends a hold at once: a suspended app can't run the cap's timer, so a hold left up
    /// would last until the app came back (70 s and 6 min in a phone export).
    func testLeavingTheForegroundEndsTheHold() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(30))
        let summary = settle.endForInactiveScene(at: at(40))
        XCTAssertEqual(summary, .init(
            cause: .resize, ending: .inactive, duration: .milliseconds(40), outputs: 1, firstOutput: .milliseconds(30),
            start: at(0), awaitedResizeReprint: true
        ))
        XCTAssertFalse(settle.isHolding)
        XCTAssertNil(settle.endForInactiveScene(at: at(50)), "nothing held, nothing to end")
    }

    /// A resize while the app isn't active (tmux resizing panes as the app goes to the background) holds nothing:
    /// nobody sees its redraw, and the cap couldn't end it.
    func testAResizeWhileInactiveHoldsNothing() {
        var settle = GhosttyRedrawSettle()
        XCTAssertFalse(settle.begin(.resize, at: at(0), isSceneActive: false))
        XCTAssertFalse(settle.isHolding)
        XCTAssertNil(settle.deadline)
    }

    // MARK: Redraw position

    private func state(total: UInt64, offset: UInt64) -> GhosttySurfaceScrollState {
        GhosttySurfaceScrollState(total: total, offset: offset, len: 44, cellOffset: 0)
    }

    /// Scrolled up, the top rows are kept; a shrinking history is a clear, measured once the history is back.
    func testAClearWhileScrolledUpIsMeasuredOnceItsHistoryIsBack() {
        var probe = GhosttyRedrawPositionProbe()
        let reading = state(total: 644, offset: 300)
        XCTAssertEqual(probe.observe(from: state(total: 644, offset: 600), to: reading, at: at(0)), .capture)
        probe.capture(["line 301", "line 302", "line 303", "line 304"], offset: 300)
        XCTAssertEqual(probe.topRows, ["line 301", "line 302", "line 303"])
        XCTAssertEqual(probe.observe(from: reading, to: state(total: 645, offset: 300), at: at(10)), .none)

        XCTAssertEqual(probe.observe(from: state(total: 645, offset: 300), to: state(total: 44, offset: 0), at: at(20)), .cleared(1))
        XCTAssertEqual(probe.observe(from: state(total: 44, offset: 0), to: state(total: 300, offset: 0), at: at(40)), .none)
        XCTAssertEqual(probe.observe(from: state(total: 300, offset: 0), to: state(total: 645, offset: 301), at: at(60)), .regained(1))
        XCTAssertEqual(probe.observe(from: state(total: 645, offset: 301), to: state(total: 646, offset: 301), at: at(70)), .none)

        XCTAssertNil(probe.finish(2), "only the clear being reprinted ends")
        let clear = probe.finish(1)
        XCTAssertEqual(clear?.topRows, ["line 301", "line 302", "line 303"])
        XCTAssertEqual(clear?.rowsAboveBottom, 645 - 44 - 300)
        XCTAssertNil(probe.finish(1))
    }

    /// At the bottom nothing is kept, so a clear there isn't measured.
    func testAClearAtTheBottomIsNotMeasured() {
        var probe = GhosttyRedrawPositionProbe()
        XCTAssertEqual(probe.observe(from: state(total: 643, offset: 599), to: state(total: 644, offset: 600), at: at(0)), .none)
        XCTAssertEqual(probe.observe(from: state(total: 644, offset: 600), to: state(total: 44, offset: 0), at: at(10)), .none)
        XCTAssertNil(probe.clear)
    }

    func testTheTopRowsMoveToTheirNearestMatchOnScreen() {
        let top = ["line 301", "line 302", "line 303"]
        XCTAssertEqual(GhosttyRedrawPositionProbe.moved(from: top, to: ["line 301", "line 302"]), 0)
        XCTAssertEqual(GhosttyRedrawPositionProbe.moved(from: top, to: ["line 299", "line 300", "line 301"]), 2)
        XCTAssertEqual(GhosttyRedrawPositionProbe.moved(from: top, to: ["line 303", "line 304"]), -2)
        XCTAssertNil(GhosttyRedrawPositionProbe.moved(from: top, to: ["line 1", "line 2"]))
        XCTAssertNil(GhosttyRedrawPositionProbe.moved(from: ["", ""], to: ["", ""]), "blank rows match nothing")
    }

    /// A held place's search that didn't move the viewport lets its frame go at once, cut away.
    func testAnAnchorSearchThatDidntMoveEndsAtOnce() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.anchorSearch, at: at(0))
        XCTAssertEqual(settle.holdCause, .anchorSearch)
        let summary = settle.placed(moved: false, at: at(2))
        XCTAssertEqual(summary?.ending, .placed)
        XCTAssertEqual(summary?.cause, .anchorSearch)
        XCTAssertFalse(settle.isHolding)
        XCTAssertNil(settle.holdCause)
    }

    /// A search that moved the viewport holds its frame until the new position has been drawn, whatever output
    /// does meanwhile, then cuts it away.
    func testAnAnchorSearchThatMovedEndsOnceTheNewPositionIsDrawn() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.anchorSearch, at: at(0))
        XCTAssertNil(settle.placed(moved: true, at: at(5)))
        settle.noteOutput(at: at(30))
        XCTAssertEqual(settle.deadline, at(5) + GhosttyRedrawSettle.placeDelay)
        XCTAssertNil(settle.expire(at: at(54)))
        XCTAssertEqual(settle.expire(at: at(55))?.ending, .placed)
    }

    /// A search inside a hold a resize started leaves that hold to end as it would; input still ends either at once.
    func testAnAnchorSearchLeavesAResizeHoldAlone() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.begin(.anchorSearch, at: at(10))
        settle.noteOutput(at: at(10))
        XCTAssertEqual(settle.holdCause, .resize)
        XCTAssertNil(settle.placed(moved: false, at: at(12)))
        XCTAssertNil(settle.placed(moved: true, at: at(12)))
        XCTAssertEqual(settle.expire(at: at(130))?.ending, .quiet)

        settle.begin(.anchorSearch, at: at(200))
        XCTAssertNil(settle.placed(moved: true, at: at(205)))
        XCTAssertEqual(settle.noteInput(at: at(210))?.ending, .input)
    }

    /// A cleared place whose rows are still to come keeps the frame past the short cap, through searches that don't
    /// find them, until it is placed; then the frame is cut away once the place has been drawn.
    func testAnAwaitedPlaceHoldsUntilItIsPlaced() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.anchorSearch, at: at(0))
        settle.awaitPlace(by: at(1500))
        XCTAssertEqual(settle.placeDeadline, at(1500))
        XCTAssertEqual(settle.deadline, at(1500))
        settle.noteOutput(at: at(600))
        XCTAssertNil(settle.placed(moved: false, at: at(700)), "a search that didn't find the rows ended it")
        XCTAssertNil(settle.placed(moved: true, at: at(710)))
        XCTAssertNil(settle.expire(at: at(800)))
        XCTAssertTrue(settle.isHolding)

        settle.place(at: at(900))
        XCTAssertNil(settle.placeDeadline)
        XCTAssertEqual(settle.deadline, at(900) + GhosttyRedrawSettle.placeDelay)
        XCTAssertNil(settle.placed(moved: false, at: at(910)), "a later search's cover ended it before the place drew")
        XCTAssertNil(settle.expire(at: at(949)))
        XCTAssertEqual(settle.expire(at: at(950))?.ending, .placed)
        XCTAssertNil(settle.placeDeadline)
    }

    /// Input ends an awaited place's hold at once; and only a hold a search began can await a place.
    func testAnAwaitedPlaceEndsAtInputAndNeedsASearchHold() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.anchorSearch, at: at(0))
        settle.awaitPlace(by: at(1500))
        XCTAssertEqual(settle.noteInput(at: at(300))?.ending, .input)
        XCTAssertNil(settle.placeDeadline)

        settle.begin(.clear, at: at(400))
        settle.awaitPlace(by: at(1900))
        XCTAssertNil(settle.placeDeadline, "a clear hold awaited a place")
        settle.noteOutput(at: at(410))
        XCTAssertEqual(settle.expire(at: at(530))?.ending, .quiet)
    }

    /// A search's frame is cut away however its hold ends: placed, or input while the search's position, or a
    /// cleared place still to be drawn, is under it, where a crossfade would show the two positions over each other.
    /// A clear's frame is cut away too; a resize's and a switch's crossfade, input or not.
    func testAnAnchorSearchsFrameIsCutAwayEvenWhenInputEndsIt() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.anchorSearch, at: at(0))
        XCTAssertNil(settle.placed(moved: true, at: at(5)))
        let input = settle.noteInput(at: at(20))
        XCTAssertEqual(input?.ending, .input)
        XCTAssertEqual(input?.cutsAway, true, "input while placed-pending crossfaded")

        settle.begin(.anchorSearch, at: at(100))
        settle.awaitPlace(by: at(1600))
        XCTAssertEqual(settle.noteInput(at: at(300))?.cutsAway, true, "input while a place was awaited crossfaded")

        settle.begin(.anchorSearch, at: at(400))
        XCTAssertEqual(settle.placed(moved: false, at: at(402))?.cutsAway, true)

        for cause in [GhosttyRedrawSettle.Cause.resize, .clear, .paneSwitch] {
            settle.begin(cause, at: at(500))
            XCTAssertEqual(settle.noteInput(at: at(510))?.cutsAway, cause == .clear, "\(cause) at input")
        }
        settle.begin(.paneSwitch, at: at(600))
        XCTAssertEqual(settle.expire(at: at(720))?.cutsAway, false)
    }

    // MARK: Waiting for the reprint

    /// An armed hold waits `firstOutputWait` for the reprint and ends with `noOutput` when none comes.
    func testAnArmedHoldEndsWithNoOutputAfterTheFirstOutputWait() {
        for cause in [GhosttyRedrawSettle.Cause.resize, .clear] {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0))
            XCTAssertEqual(settle.deadline, at(600))
            XCTAssertNil(settle.expire(at: at(599)), "quiet doesn't count before any output")
            XCTAssertEqual(settle.expire(at: at(600)), .init(
                cause: cause, ending: .noOutput, duration: .milliseconds(600), outputs: 0, firstOutput: nil,
                start: at(0), awaitedResizeReprint: cause == .resize
            ))
            XCTAssertEqual(GhosttyRedrawSettle.Ending.noOutput.rawValue, "no_output")
        }
    }

    /// Output ends the armed wait; the quiet window counts from it.
    func testQuietCountsFromTheFirstOutputOnceOneArrives() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(400))
        XCTAssertEqual(settle.deadline, at(520))
        XCTAssertNil(settle.expire(at: at(519)))
        XCTAssertEqual(settle.expire(at: at(520))?.ending, .quiet)
    }

    /// Output that goes on past `cap` keeps the hold until `burstCap`.
    func testABurstPastTheCapEndsAtTheBurstCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.clear, at: at(0))
        for ms in stride(from: 50, through: 2950, by: 50) {
            settle.noteOutput(at: at(ms))
            XCTAssertNil(settle.expire(at: at(ms)), "still bursting at \(ms) ms")
        }
        XCTAssertEqual(settle.deadline, at(3000))
        XCTAssertEqual(settle.expire(at: at(3000))?.ending, .cap)
    }

    /// Past `cap`, output slowing to under three in 200 ms ends the hold.
    func testABurstThatSlowsPastTheCapEndsThen() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        for ms in stride(from: 50, through: 2100, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertNil(settle.expire(at: at(2100)))
        settle.noteOutput(at: at(2150))
        settle.noteOutput(at: at(2200))
        XCTAssertEqual(settle.deadline, at(2300))
        XCTAssertNil(settle.expire(at: at(2299)))
        XCTAssertEqual(settle.expire(at: at(2300))?.ending, .cap)
    }

    /// Output that had already slowed at `cap` ends the hold there, not at `burstCap`.
    func testSlowOutputEndsAtTheCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        for ms in [1000, 1500, 1900, 1950] { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(2000))
        XCTAssertEqual(settle.expire(at: at(2000))?.ending, .cap)
    }

    /// A resize in an armed hold restarts the first-output wait but not the hold's start.
    func testAResizeWhileArmedRestartsTheWaitNotTheStart() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        XCTAssertFalse(settle.begin(.resize, at: at(300)))
        XCTAssertEqual(settle.deadline, at(900))
        XCTAssertNil(settle.expire(at: at(600)))
        let summary = settle.expire(at: at(900))
        XCTAssertEqual(summary?.ending, .noOutput)
        XCTAssertEqual(summary?.duration, .milliseconds(900))

        settle.begin(.resize, at: at(2000))
        for ms in stride(from: 2300, through: 3500, by: 300) { _ = settle.begin(.resize, at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(2000) + GhosttyRedrawSettle.cap, "the cap still bounds the whole hold")
    }

    /// A resize once the reprint has begun waits for quiet from the resize, but the hold keeps its start, so its
    /// duration and its time to first output still count from when it began.
    func testAResizeAfterOutputMovesTheQuietWindowNotTheStart() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(100))
        XCTAssertEqual(settle.deadline, at(220))
        XCTAssertFalse(settle.begin(.resize, at: at(200)))
        XCTAssertEqual(settle.deadline, at(320))
        XCTAssertNil(settle.expire(at: at(220)))
        XCTAssertEqual(settle.expire(at: at(320)), .init(
            cause: .resize, ending: .quiet, duration: .milliseconds(320), outputs: 1, firstOutput: .milliseconds(100),
            start: at(0), awaitedResizeReprint: true
        ))
    }

    /// An armed hold whose wait the resizes keep restarting still ends at `cap` from its start, as `cap`.
    func testAnArmedHoldEndsAtTheCapFromItsStart() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.clear, at: at(0))
        XCTAssertFalse(settle.begin(.resize, at: at(1500)))
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.cap)
        XCTAssertNil(settle.expire(at: at(1999)))
        XCTAssertEqual(settle.expire(at: at(2000)), .init(
            cause: .clear, ending: .cap, duration: .milliseconds(2000), outputs: 0, firstOutput: nil,
            start: at(0)
        ))
    }

    // MARK: Re-arming at tmux's size

    /// tmux's size reaching a hold that has seen output puts it back to armed: what came before isn't the reprint,
    /// so it waits `firstOutputWait` from the re-arm for the first output, then quiet from that output. Its start,
    /// and so its duration and time to first output, stay where the hold began.
    func testARearmReturnsAReceivingHoldToArmedAndKeepsItsStart() {
        for cause in [GhosttyRedrawSettle.Cause.resize, .clear] {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0))
            settle.noteOutput(at: at(30))
            XCTAssertEqual(settle.deadline, at(150))
            XCTAssertTrue(settle.rearm(at: at(40)))
            XCTAssertEqual(settle.deadline, at(640), "armed: the first-output wait from the re-arm")
            XCTAssertNil(settle.expire(at: at(160)), "quiet doesn't count before the reprint's first output")
            settle.noteOutput(at: at(190))
            XCTAssertEqual(settle.deadline, at(310))
            XCTAssertEqual(settle.expire(at: at(310)), .init(
                cause: cause, ending: .quiet, duration: .milliseconds(310), outputs: 1,
                firstOutput: .milliseconds(190), start: at(0), awaitedResizeReprint: cause == .resize
            ))
        }
    }

    /// A re-arm with no reprint after it ends with `noOutput` once the wait from the re-arm passes.
    func testARearmWithNoReprintEndsWithNoOutput() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(30))
        settle.rearm(at: at(40))
        XCTAssertNil(settle.expire(at: at(639)))
        XCTAssertEqual(settle.expire(at: at(640)), .init(
            cause: .resize, ending: .noOutput, duration: .milliseconds(640), outputs: 0, firstOutput: nil,
            start: at(0), awaitedResizeReprint: true
        ))
    }

    /// A re-arm can't carry a hold past its caps, which count from its start: armed, it ends at `cap`; with the
    /// reprint streaming after it, at `burstCap` at the latest.
    func testARearmKeepsTheCapsFromTheStart() {
        var armed = GhosttyRedrawSettle()
        armed.begin(.resize, at: at(0))
        armed.noteOutput(at: at(100))
        armed.rearm(at: at(1900))
        XCTAssertEqual(armed.deadline, at(0) + GhosttyRedrawSettle.cap)
        XCTAssertEqual(armed.expire(at: at(2000))?.ending, .cap)

        var streaming = GhosttyRedrawSettle()
        streaming.begin(.resize, at: at(0))
        streaming.rearm(at: at(2500))
        for ms in stride(from: 2550, through: 2950, by: 50) { streaming.noteOutput(at: at(ms)) }
        XCTAssertEqual(streaming.deadline, at(0) + GhosttyRedrawSettle.burstCap)
        XCTAssertEqual(streaming.expire(at: at(3000))?.ending, .cap)
    }

    /// A held place's search counts quiet from its start, so tmux's size doesn't re-arm it; nor does it start a
    /// hold. (A pane switch's hold waits for the arriving pane's reprint instead: see the tests below.)
    func testARearmLeavesHoldsThatDontWaitForTheReprint() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.anchorSearch, at: at(0))
        settle.noteOutput(at: at(30))
        let deadline = settle.deadline
        XCTAssertFalse(settle.rearm(at: at(40)))
        XCTAssertEqual(settle.deadline, deadline)
        XCTAssertEqual(settle.expire(at: at(150))?.outputs, 1)
        var idle = GhosttyRedrawSettle()
        XCTAssertFalse(idle.rearm(at: at(0)))
        XCTAssertFalse(idle.isHolding)
    }

    // MARK: A switch to a pane tmux resized

    /// A zoomed window's hidden pane keeps its split width, and its program drew its rows at that width. The switch
    /// to it makes tmux resize it to the window, and the program redraws only once it has the size (pi took 800 ms
    /// on a phone), so until then the pane shows its rows at the old width, wrapped at half the screen. The switch's
    /// hold waits for that reprint, up to `switchOutputWait`, rather than counting quiet from its start; only the
    /// program's output begins it, not the pane's recapture.
    func testASwitchToAResizedPaneWaitsForItsReprint() {
        var settle = GhosttyRedrawSettle()
        XCTAssertTrue(settle.begin(.paneSwitch, at: at(0), awaitsReprint: true))
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.switchOutputWait)
        XCTAssertNil(settle.expire(at: at(120)), "quiet from its start doesn't end it")
        settle.noteOutput(at: at(300))
        XCTAssertEqual(
            settle.deadline, at(0) + GhosttyRedrawSettle.switchOutputWait, "a recapture isn't the program's reprint"
        )
        XCTAssertNil(settle.expire(at: at(500)))

        settle.noteProgramOutput(at: at(800))
        settle.noteClear()
        settle.noteOutput(at: at(850))
        XCTAssertEqual(settle.deadline, at(850) + GhosttyRedrawSettle.quietWindow)
        XCTAssertNil(settle.expire(at: at(960)))
        XCTAssertEqual(settle.expire(at: at(970)), .init(
            cause: .paneSwitch, ending: .quiet, duration: .milliseconds(970), outputs: 2,
            firstOutput: .milliseconds(800), start: at(0), awaitedResizeReprint: true
        ))
    }

    /// A full-screen program that draws without pause (10 frames a second) after its repaint for the switch's size:
    /// the hold ends `repaintLimit` after the repaint reached the bottom, its whole screen drawn by then, not at
    /// the cap. The hold ran to the cap, since the program's output was never quiet.
    func testASwitchToAFullScreenProgramThatNeverPausesEndsAfterItsRepaint() {
        XCTAssertEqual(GhosttyRedrawSettle.repaintLimit, .milliseconds(100))
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        XCTAssertFalse(settle.noteFullScreenRepaintDrawn(at: at(100)), "drawn before its clear")
        XCTAssertTrue(settle.noteFullScreenClear(at: at(150)))
        XCTAssertFalse(settle.noteFullScreenClear(at: at(160)), "a second clear moved the repaint's start")
        XCTAssertTrue(settle.noteFullScreenRepaintDrawn(at: at(170)))
        XCTAssertFalse(settle.noteFullScreenRepaintDrawn(at: at(180)), "drawn twice")
        for ms in stride(from: 170, through: 2000, by: 40) {
            settle.noteOutput(at: at(ms))
            if ms >= 250 { break }
        }
        XCTAssertNil(settle.expire(at: at(269)))
        XCTAssertEqual(settle.expire(at: at(270)), .init(
            cause: .paneSwitch, ending: .repainted, duration: .milliseconds(270), outputs: 4,
            firstOutput: .milliseconds(150), start: at(0), awaitedResizeReprint: true
        ))
    }

    /// A full-screen program's repaint drawn at once: the hold ends `repaintGap` after its output pauses.
    func testASwitchToAFullScreenProgramEndsOnceItsRepaintPauses() {
        XCTAssertEqual(GhosttyRedrawSettle.repaintGap, .milliseconds(50))
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteFullScreenClear(at: at(150))
        settle.noteFullScreenRepaintDrawn(at: at(150))
        settle.noteOutput(at: at(170))
        XCTAssertEqual(settle.deadline, at(220))
        XCTAssertEqual(settle.expire(at: at(220))?.ending, .repainted)
    }

    /// A repaint the link splits into parts a pause apart isn't cut short at a pause before its bottom: until
    /// drawn the hold waits for `unfinishedRepaintGap`, and once drawn ends `repaintGap` after its output pauses.
    func testARepaintSplitByTheLinkWaitsForItsLastRow() {
        XCTAssertEqual(GhosttyRedrawSettle.unfinishedRepaintGap, .milliseconds(250))
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteFullScreenClear(at: at(150))
        settle.noteOutput(at: at(150))
        settle.noteOutput(at: at(350))
        XCTAssertEqual(settle.deadline, at(600))
        XCTAssertNil(settle.expire(at: at(550)), "ended at a pause between the repaint's parts")
        settle.noteFullScreenRepaintDrawn(at: at(550))
        settle.noteOutput(at: at(550))
        XCTAssertEqual(settle.deadline, at(600))
        XCTAssertEqual(settle.expire(at: at(600))?.ending, .repainted)
    }

    /// A repaint never seen to reach the bottom (one moving the cursor otherwise) ends once its output pauses for
    /// `unfinishedRepaintGap`, or `unfinishedRepaintLimit` after its clear.
    func testARepaintNeverSeenWholeEndsAfterALongerPauseOrTheLimit() {
        XCTAssertEqual(GhosttyRedrawSettle.unfinishedRepaintLimit, .seconds(1))
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteFullScreenClear(at: at(150))
        settle.noteOutput(at: at(170))
        XCTAssertEqual(settle.expire(at: at(420))?.ending, .repainted)

        settle.begin(.paneSwitch, at: at(1000), awaitsReprint: true)
        settle.noteFullScreenClear(at: at(1150))
        for ms in stride(from: 1200, through: 2200, by: 200) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(2150))
    }

    /// A synchronized update's end after the clear marks the repaint drawn, as reaching the bottom does.
    func testASynchronizedUpdateEndAfterTheClearMarksTheRepaintDrawn() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteFullScreenClear(at: at(150))
        settle.noteOutput(at: at(170))
        XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(180)))
        XCTAssertEqual(settle.deadline, at(230))
        XCTAssertEqual(settle.expire(at: at(230))?.ending, .repainted)
    }

    /// A clear on the alternate screen ends no other hold early: not a switch's that doesn't wait for a reprint, nor
    /// a resize's. tmux's size arriving after it waits for the repaint at that size.
    func testAFullScreenClearOutsideASwitchReprintChangesNothing() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        XCTAssertFalse(settle.noteFullScreenClear(at: at(10)))
        settle.noteInput(at: at(20))
        settle.begin(.resize, at: at(100))
        XCTAssertFalse(settle.noteFullScreenClear(at: at(110)))
        settle.noteInput(at: at(120))

        settle.begin(.paneSwitch, at: at(200), awaitsReprint: true)
        settle.noteFullScreenClear(at: at(220))
        XCTAssertTrue(settle.rearm(at: at(260)))
        XCTAssertNil(settle.expire(at: at(600)), "the repaint before tmux's size ended the hold")
        XCTAssertTrue(settle.noteFullScreenClear(at: at(700)))
        settle.noteFullScreenRepaintDrawn(at: at(700))
        XCTAssertEqual(settle.expire(at: at(750))?.ending, .repainted)
    }

    /// A program that never redraws for the size leaves the frame up for `switchOutputWait`, no longer.
    func testASwitchWhoseReprintNeverComesEndsAfterTheWait() {
        XCTAssertEqual(GhosttyRedrawSettle.switchOutputWait, .seconds(1))
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteOutput(at: at(200))
        XCTAssertNil(settle.expire(at: at(999)))
        XCTAssertEqual(settle.expire(at: at(1000))?.ending, .noOutput)
    }

    /// tmux's size can reach the arriving pane after the switch's hold began: the hold then waits for the reprint
    /// from that size on.
    func testTmuxSizeDuringASwitchHoldWaitsForTheReprint() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        XCTAssertEqual(settle.deadline, at(120))
        XCTAssertTrue(settle.rearm(at: at(50)))
        XCTAssertEqual(settle.deadline, at(50) + GhosttyRedrawSettle.switchOutputWait)
        settle.noteOutput(at: at(100))
        XCTAssertEqual(settle.deadline, at(50) + GhosttyRedrawSettle.switchOutputWait)
        settle.noteProgramOutput(at: at(400))
        XCTAssertEqual(settle.expire(at: at(520))?.ending, .quiet)
    }

    /// The app shows a zoomed window's hidden pane as soon as it is chosen; over a slow link (a phone's VPN) tmux's
    /// answer, the pane's new width, comes a round trip later, and Ink's reprint at it after that. A hold that counted
    /// quiet from its start ended before either, showing the rows Ink had wrapped at the split width. A hold that
    /// awaits the size doesn't end on quiet: it waits for the size, then for output after it, capped as before.
    func testASwitchHoldAwaitingItsSizeWaitsForTheSizeThenTheReprint() {
        var settle = GhosttyRedrawSettle()
        XCTAssertTrue(settle.begin(.paneSwitch, at: at(0), awaitsReprint: true, awaitsSize: true))
        XCTAssertNil(settle.expire(at: at(120)), "quiet from its start doesn't end it")
        XCTAssertNil(settle.expire(at: at(500)))

        XCTAssertTrue(settle.rearm(at: at(550)), "tmux's size for the pane")
        XCTAssertEqual(settle.deadline, at(550) + GhosttyRedrawSettle.switchOutputWait)
        settle.noteProgramOutput(at: at(600))
        settle.noteClear()
        XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(610)))
        XCTAssertEqual(settle.expire(at: at(660)), .init(
            cause: .paneSwitch, ending: .synced, duration: .milliseconds(660), outputs: 1,
            firstOutput: .milliseconds(600), start: at(0), awaitedResizeReprint: true
        ))
    }

    /// A size that never comes (the pane isn't resized after all, or the link is slower still) ends the hold after
    /// `switchOutputWait`, as a reprint that never comes does, and says nothing of whether the program reprints.
    func testASwitchHoldWhoseSizeNeverComesEndsAfterTheWaitAndTeachesNothing() throws {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true, awaitsSize: true)
        XCTAssertNil(settle.expire(at: at(999)))
        let summary = settle.expire(at: at(1000))
        XCTAssertEqual(summary?.ending, .noOutput)
        XCTAssertEqual(summary?.awaitedResizeReprint, false)
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("claude")
        policy.noteHoldEnded(try XCTUnwrap(summary), changedWidth: true)
        XCTAssertNil(policy.reprints)
    }

    /// tmux's size for the switch reaching a pane whose program won't reprint for it: the switch's hold doesn't wait
    /// for a reprint, and ends after its quiet window as before.
    func testTmuxSizeDuringASwitchHoldOverAPaneThatWontReprintKeepsItShort() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        XCTAssertFalse(settle.rearm(at: at(50), switchAwaitsReprint: false))
        XCTAssertEqual(settle.deadline, at(120))
        let summary = settle.expire(at: at(120))
        XCTAssertEqual(summary?.ending, .quiet)
        XCTAssertEqual(summary?.awaitedResizeReprint, false)
    }

    /// A switch's hold over a pane that won't reprint ends `placeDelay` after the pane took tmux's size for the
    /// switch, before its quiet window, whatever output follows; a hold waiting for the reprint ignores the size.
    func testASwitchHoldOverAPaneThatWontReprintEndsSoonAfterItsSize() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        settle.noteOutput(at: at(60))
        XCTAssertTrue(settle.noteSwitchSize(at: at(60)))
        settle.noteOutput(at: at(90))
        XCTAssertEqual(settle.deadline, at(110))
        XCTAssertNil(settle.expire(at: at(109)))
        XCTAssertEqual(settle.expire(at: at(110))?.ending, .sized)

        var waiting = GhosttyRedrawSettle()
        waiting.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        XCTAssertFalse(waiting.noteSwitchSize(at: at(60)))
        var idle = GhosttyRedrawSettle()
        XCTAssertFalse(idle.noteSwitchSize(at: at(0)))
    }

    /// Build 33 on a phone: a switch to a pane that tmux widened from 3 columns paused it to recapture it, and the
    /// recapture took 750 ms. The switch's hold ended on quiet at 122 ms, and for those 750 ms the pane showed the
    /// rows its program had drawn 3 columns wide, one character per line. Until tmux continues the pane, its screen
    /// is the one from before the pause, so the hold doesn't end on quiet or its size, and ends just after the continue.
    func testASwitchHoldOverAPausedPaneEndsOnlyOnceTheRecaptureIsIn() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        XCTAssertTrue(settle.noteOutputPaused())
        XCTAssertTrue(settle.noteSwitchSize(at: at(40)))
        XCTAssertNil(settle.expire(at: at(122)), "quiet from its start")
        XCTAssertNil(settle.expire(at: at(500)), "its short cap")
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.cap)
        XCTAssertTrue(settle.noteOutputResumed(at: at(750)))
        XCTAssertEqual(settle.deadline, at(750) + GhosttyRedrawSettle.placeDelay)
        XCTAssertNil(settle.expire(at: at(799)))
        let summary = settle.expire(at: at(800))
        XCTAssertEqual(summary?.ending, .recaptured)
        XCTAssertEqual(summary?.recaptured, true)
    }

    /// A switch's hold waiting for the reprint of a pane tmux paused: the reprint can come inside the recapture rather
    /// than as output, so once the recapture is in, the hold doesn't wait out the rest of `switchOutputWait`.
    /// Ending without output, it says nothing of whether the program reprints.
    func testASwitchHoldAwaitingAReprintEndsAfterARecaptureThatOutlastsTheWait() throws {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true, awaitsSize: true)
        XCTAssertTrue(settle.noteOutputPaused())
        XCTAssertTrue(settle.rearm(at: at(30)))
        XCTAssertNil(settle.expire(at: at(1030)), "the reprint's wait, with the pane still paused")
        settle.noteOutputResumed(at: at(1150))
        let summary = try XCTUnwrap(settle.expire(at: at(1200)))
        XCTAssertEqual(summary.ending, .recaptured)

        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("claude")
        policy.noteHoldEnded(summary, changedWidth: true)
        XCTAssertNil(policy.reprints, "a recaptured pane may have reprinted inside the recapture")
    }

    /// A recapture that comes in before the reprint's wait runs out leaves the hold waiting for the reprint, as before;
    /// a wait that then runs out with no output still tells nothing, as the reprint may have been in the recapture.
    func testAnEarlyRecaptureLeavesTheReprintsWaitAndTeachesNothing() throws {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteOutputPaused()
        settle.noteOutputResumed(at: at(300))
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.switchOutputWait)
        let summary = try XCTUnwrap(settle.expire(at: at(1000)))
        XCTAssertEqual(summary.ending, .noOutput)
        XCTAssertTrue(summary.recaptured)

        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("claude")
        policy.noteHoldEnded(summary, changedWidth: true)
        XCTAssertNil(policy.reprints)
    }

    /// A pause whose continue never comes ends the hold at `cap`; input ends it at once. Only a switch's hold waits for
    /// a recapture, and a continue with none paused changes nothing.
    func testARecaptureThatNeverComesEndsTheSwitchHoldAtTheCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        settle.noteOutputPaused()
        XCTAssertNil(settle.expire(at: at(1999)))
        XCTAssertEqual(settle.expire(at: at(2000))?.ending, .cap)

        settle.begin(.paneSwitch, at: at(3000))
        settle.noteOutputPaused()
        XCTAssertEqual(settle.noteInput(at: at(3100))?.ending, .input)

        var resize = GhosttyRedrawSettle()
        resize.begin(.resize, at: at(0))
        XCTAssertFalse(resize.noteOutputPaused())
        var idle = GhosttyRedrawSettle()
        XCTAssertFalse(idle.noteOutputPaused())
        XCTAssertFalse(idle.noteOutputResumed(at: at(0)))
    }

    /// A switch's frame is the pane left, not the one arriving: it gives way in two frames at 60 Hz, not in a
    /// crossfade of the two panes. Any other hold's frame is the same pane's, and fades out as before.
    func testASwitchsFrameGivesWayInTwoFrames() throws {
        func fade(_ cause: GhosttyRedrawSettle.Cause) -> TimeInterval? {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0))
            return settle.noteInput(at: at(10))?.releaseFade
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(fade(.paneSwitch)), 2.0 / 60)
        XCTAssertEqual(fade(.resize), 0.12)
        XCTAssertEqual(fade(.clear), 0.12)
    }

    /// A hold says whether it waited for a reprint at a size tmux gave the pane: a resize's does, and a switch's
    /// over a pane tmux resized for it; a plain switch's and a clear's don't.
    func testAHoldSaysWhetherItAwaitedAResizesReprint() {
        func ended(_ cause: GhosttyRedrawSettle.Cause, awaitsReprint: Bool = false) -> Bool? {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0), awaitsReprint: awaitsReprint)
            return settle.noteInput(at: at(10))?.awaitedResizeReprint
        }
        XCTAssertEqual(ended(.resize), true)
        XCTAssertEqual(ended(.paneSwitch, awaitsReprint: true), true)
        XCTAssertEqual(ended(.paneSwitch), false)
        XCTAssertEqual(ended(.clear), false)
    }

    /// Ink draws its reprint in a synchronized update: the switch's hold ends with it, not at quiet, which its spinner
    /// keeps from coming.
    func testASwitchReprintInASynchronizedUpdateEndsWithIt() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0), awaitsReprint: true)
        settle.noteProgramOutput(at: at(300))
        settle.noteClear()
        for ms in stride(from: 350, through: 900, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(900)))
        XCTAssertEqual(settle.deadline, at(900) + GhosttyRedrawSettle.placeDelay)
        XCTAssertEqual(settle.expire(at: at(950))?.ending, .synced)
    }

    /// Only a switch's hold waiting for the reprint hears of the program's output: anywhere else the terminal's change
    /// that brings it is what counts.
    func testProgramOutputOutsideASwitchReprintChangesNothing() {
        var idle = GhosttyRedrawSettle()
        idle.noteProgramOutput(at: at(0))
        XCTAssertFalse(idle.isHolding)
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        settle.noteProgramOutput(at: at(60))
        XCTAssertEqual(settle.deadline, at(120))
        XCTAssertEqual(settle.expire(at: at(120))?.outputs, 0)
    }

    /// A clear's hop to main holds the frame only while the frame on screen is surely from before the clear.
    func testAClearHopIsOnTimeUpToTheLimit() {
        XCTAssertEqual(GhosttyRedrawSettle.clearHopLimit, .milliseconds(12))
        XCTAssertTrue(GhosttyRedrawSettle.isClearHopOnTime(scannedAt: at(0), at: at(0)))
        XCTAssertTrue(GhosttyRedrawSettle.isClearHopOnTime(scannedAt: at(0), at: at(12)))
        XCTAssertFalse(GhosttyRedrawSettle.isClearHopOnTime(scannedAt: at(0), at: at(13)))
        XCTAssertFalse(GhosttyRedrawSettle.isClearHopOnTime(scannedAt: at(0), at: at(200)))
    }

    /// Pane switches and anchor searches keep the short cap and count quiet from their start.
    func testPaneSwitchAndAnchorSearchAreNotArmed() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.paneSwitch, at: at(0))
        XCTAssertEqual(settle.deadline, at(120))
        XCTAssertEqual(settle.expire(at: at(120))?.ending, .quiet)

        settle.begin(.anchorSearch, at: at(1000))
        XCTAssertEqual(settle.expire(at: at(1120))?.ending, .quiet)

        settle.begin(.paneSwitch, at: at(2000))
        for ms in stride(from: 2050, through: 2700, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(2500), "no burst cap past 500 ms")
        XCTAssertEqual(settle.expire(at: at(2500))?.ending, .cap)
    }

    // MARK: The render hold's timeout

    /// When the fork's render hold times out over a hold that waits for the reprint, the rest of the program's
    /// synchronized update plays behind the frame: the hold goes back to armed, and its caps count again from the
    /// timeout. Its start, and so its duration, stay where the hold began.
    func testARenderHoldTimeoutCoversTheRestOfTheUpdate() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        for ms in stride(from: 150, through: 2450, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertTrue(settle.renderHoldTimedOut(at: at(2500), blockBegan: at(0)))
        XCTAssertEqual(settle.holdCause, .resize)
        XCTAssertEqual(
            settle.deadline, at(3000), "armed: the first-output wait, bounded by the block's 3 s"
        )
        for ms in stride(from: 2550, through: 2650, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertNil(settle.expire(at: at(2700)))
        XCTAssertEqual(settle.deadline, at(2770))
        XCTAssertEqual(settle.expire(at: at(2770)), .init(
            cause: .resize, ending: .quiet, duration: .milliseconds(2770), outputs: 3,
            firstOutput: .milliseconds(150), start: at(0), awaitedResizeReprint: true
        ))
    }

    /// The timeout moves a hold's caps once: a program that keeps leaving its updates open can't hold the frame
    /// for more than the caps after the first timeout.
    func testARenderHoldTimeoutMovesTheCapsOnlyOnce() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.clear, at: at(0))
        settle.noteOutput(at: at(100))
        XCTAssertTrue(settle.renderHoldTimedOut(at: at(1000), blockBegan: at(0)))
        settle.noteOutput(at: at(1100))
        XCTAssertFalse(settle.renderHoldTimedOut(at: at(2500), blockBegan: at(0)))
        for ms in stride(from: 2550, through: 4500, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(1000) + GhosttyRedrawSettle.cap)
        XCTAssertEqual(settle.expire(at: at(3000))?.ending, .cap)

        settle.begin(.clear, at: at(5000))
        XCTAssertTrue(
            settle.renderHoldTimedOut(at: at(5100), blockBegan: at(5000)), "a new hold can move its caps again"
        )
    }

    /// Caps a timeout moved end at `cap` from it, with no `burstCap`, however busy the output: the frame has
    /// already been up for the render hold's timeout. (Early timeout here, so the block's 3 s is past the cap.)
    func testMovedCapsEndAtTheCapWithNoBurstCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(100))
        settle.renderHoldTimedOut(at: at(500), blockBegan: at(0))
        for ms in stride(from: 550, through: 5000, by: 50) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(500) + GhosttyRedrawSettle.cap)
        XCTAssertNil(settle.expire(at: at(2499)))
        XCTAssertEqual(settle.expire(at: at(2500)), .init(
            cause: .resize, ending: .cap, duration: .milliseconds(2500), outputs: 90, firstOutput: .milliseconds(100),
            start: at(0), awaitedResizeReprint: true
        ))
    }

    // MARK: The total freeze cap

    func testTheTotalFreezeCapIsThreeSeconds() {
        XCTAssertEqual(GhosttyRedrawSettle.totalFreezeCap, .seconds(3))
    }

    /// A block that began at t0 and timed out at t0 + 2.5 s, with output streaming, has its hold end at t0 + 3 s:
    /// the render hold's freeze and the settle after it total 3 s, not the 4.5 s the caps alone would allow.
    func testAStreamingBlockThatTimedOutEndsThreeSecondsAfterItBegan() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(0))
        XCTAssertTrue(settle.renderHoldTimedOut(at: at(2500), blockBegan: at(0)))
        for ms in stride(from: 2520, through: 3400, by: 20) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(3000))
        XCTAssertNil(settle.expire(at: at(2999)))
        XCTAssertEqual(settle.expire(at: at(3000))?.ending, .cap)
        XCTAssertFalse(settle.isHolding)
    }

    /// Output that goes quiet before that ends the hold at its quiet window, as before.
    func testQuietBeforeTheTotalFreezeCapEndsEarlier() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(0))
        settle.renderHoldTimedOut(at: at(2500), blockBegan: at(0))
        settle.noteOutput(at: at(2540))
        settle.noteOutput(at: at(2600))
        XCTAssertEqual(settle.deadline, at(2720))
        XCTAssertEqual(settle.expire(at: at(2720))?.ending, .quiet)
    }

    /// The bound holds for the armed wait (no output after the timeout) and for a synchronized update's end too.
    func testTheTotalFreezeCapBoundsTheArmedWaitAndTheSyncedEnd() {
        var armed = GhosttyRedrawSettle()
        armed.begin(.resize, at: at(0))
        armed.noteOutput(at: at(0))
        armed.renderHoldTimedOut(at: at(2500), blockBegan: at(0))
        XCTAssertEqual(armed.deadline, at(3000), "600 ms of first-output wait would pass 3 s")
        XCTAssertEqual(armed.expire(at: at(3000))?.ending, .cap)

        var synced = GhosttyRedrawSettle()
        synced.begin(.clear, at: at(0))
        synced.noteOutput(at: at(0))
        synced.renderHoldTimedOut(at: at(2500), blockBegan: at(0))
        synced.noteOutput(at: at(2900))
        XCTAssertTrue(synced.noteSynchronizedUpdateEnded(at: at(2990)))
        XCTAssertEqual(synced.deadline, at(3000), "the synced end's place delay would pass 3 s")
    }

    /// The user sees the pane frozen from the earlier of the block's begin and the hold's start: a hold that began
    /// 270 ms before the block (the resize's frame, up before the reprint's first output) ends 3 s after its own
    /// start, not after the block's.
    func testTheTotalFreezeCapCountsFromTheHoldsStartWhenItBeganBeforeTheBlock() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(-270))
        settle.noteOutput(at: at(0))
        XCTAssertTrue(settle.renderHoldTimedOut(at: at(2500), blockBegan: at(0)))
        for ms in stride(from: 2520, through: 3400, by: 20) { settle.noteOutput(at: at(ms)) }
        XCTAssertEqual(settle.deadline, at(2730))
        XCTAssertEqual(settle.expire(at: at(2730))?.ending, .cap)
    }

    /// A block longer than 3 s, silent after the render hold's timeout, ends at the 3 s total, not at the armed
    /// wait's 600 ms or the cap's 2 s after the timeout.
    func testABlockLongerThanThreeSecondsEndsAtTheTotalFreezeCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(100))
        settle.renderHoldTimedOut(at: at(2500), blockBegan: at(0))
        XCTAssertEqual(settle.deadline, at(3000))
        XCTAssertNil(settle.expire(at: at(2999)))
        XCTAssertEqual(settle.expire(at: at(3000))?.ending, .cap)
    }

    /// A hold already up whose caps move after the block's 3 s ends at once: its deadline is already past.
    func testACapsMoveAfterTheTotalFreezeCapEndsTheHoldAtOnce() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(0))
        XCTAssertTrue(settle.renderHoldTimedOut(at: at(3100), blockBegan: at(0)))
        XCTAssertEqual(settle.deadline, at(3000))
        XCTAssertEqual(settle.expire(at: at(3100))?.ending, .cap)
    }

    /// A pane switch's hold and a held place's search keep their own short ending; with no hold, the timeout
    /// starts none here (the surface starts a `clear` hold with the frame).
    func testARenderHoldTimeoutLeavesHoldsThatDontWaitForTheReprint() {
        for cause in [GhosttyRedrawSettle.Cause.paneSwitch, .anchorSearch] {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0))
            let deadline = settle.deadline
            XCTAssertFalse(settle.renderHoldTimedOut(at: at(40), blockBegan: at(0)), "\(cause)")
            XCTAssertEqual(settle.deadline, deadline, "\(cause)")
        }
        var idle = GhosttyRedrawSettle()
        XCTAssertFalse(idle.renderHoldTimedOut(at: at(0), blockBegan: at(0)))
        XCTAssertFalse(idle.isHolding)
    }

    // MARK: The end of a synchronized update

    /// A program that wraps its reprint in a synchronized update (DEC 2026, as Ink does) has drawn all of it once the
    /// update ends. A hold that waits for the reprint and has seen some of it ends `placeDelay` later, once the
    /// renderer has drawn the update's last frame under it, as `synced`, however busy the output after it: a
    /// spinner faster than the quiet window would otherwise keep it to the cap.
    func testTheEndOfASynchronizedUpdateEndsAHoldThatSawOutputSoon() {
        for cause in [GhosttyRedrawSettle.Cause.resize, .clear] {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0))
            // A resize's reprint begins with its clear; a clear hold starts with one.
            if cause == .resize { settle.noteClear() }
            for ms in stride(from: 20, through: 1500, by: 50) { settle.noteOutput(at: at(ms)) }
            XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(1520)), "\(cause)")
            XCTAssertEqual(settle.deadline, at(1520) + GhosttyRedrawSettle.placeDelay, "\(cause)")
            for ms in stride(from: 1530, through: 1600, by: 20) { settle.noteOutput(at: at(ms)) }
            XCTAssertEqual(settle.deadline, at(1570), "output after the update doesn't move the end: \(cause)")
            XCTAssertNil(settle.expire(at: at(1569)), "\(cause)")
            XCTAssertEqual(settle.expire(at: at(1570)), .init(
                cause: cause, ending: .synced, duration: .milliseconds(1570), outputs: 34,
                firstOutput: .milliseconds(20), start: at(0), awaitedResizeReprint: cause == .resize
            ), "\(cause)")
        }
    }

    /// An update that ends before any output reached the hold (one from before the clear, say) isn't the reprint's:
    /// the hold goes on waiting for it.
    func testAnUpdateThatEndsBeforeAnyOutputLeavesTheHold() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.clear, at: at(0))
        XCTAssertFalse(settle.noteSynchronizedUpdateEnded(at: at(5)))
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.firstOutputWait)
        settle.noteOutput(at: at(40))
        XCTAssertEqual(settle.expire(at: at(160))?.ending, .quiet)
    }

    /// A pane switch's hold and a held place's search keep their own endings, and nothing is held for no hold.
    func testAnUpdateEndingLeavesHoldsThatDontWaitForTheReprint() {
        for cause in [GhosttyRedrawSettle.Cause.paneSwitch, .anchorSearch] {
            var settle = GhosttyRedrawSettle()
            settle.begin(cause, at: at(0))
            settle.noteOutput(at: at(30))
            let deadline = settle.deadline
            XCTAssertFalse(settle.noteSynchronizedUpdateEnded(at: at(40)), "\(cause)")
            XCTAssertEqual(settle.deadline, deadline, "\(cause)")
            XCTAssertEqual(settle.expire(at: at(150))?.ending, .quiet, "\(cause)")
        }
        var idle = GhosttyRedrawSettle()
        XCTAssertFalse(idle.noteSynchronizedUpdateEnded(at: at(0)))
        XCTAssertFalse(idle.isHolding)
    }

    /// A resize hold waits for its reprint's clear before an update's end counts. Until then the program draws at
    /// the old size, wrapping each frame (a spinner's) in an update of its own: before tmux's size arrives, and
    /// after it while the program waits to reprint. Once the clear came and the reprint's output with it, the end of
    /// its update ends the hold.
    func testAResizeHoldWaitsForItsReprintsClearBeforeAnUpdatesEnd() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.resize, at: at(0))
        settle.noteOutput(at: at(30))
        XCTAssertFalse(settle.noteSynchronizedUpdateEnded(at: at(31)), "a frame before tmux's size")
        XCTAssertTrue(settle.rearm(at: at(80)))
        settle.noteOutput(at: at(120))
        XCTAssertFalse(settle.noteSynchronizedUpdateEnded(at: at(121)), "a frame while the program waits to reprint")
        XCTAssertEqual(settle.deadline, at(240), "the frame only counted as output")
        settle.noteClear()
        settle.noteOutput(at: at(240))
        XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(300)))
        XCTAssertEqual(settle.expire(at: at(350))?.ending, .synced)
    }

    /// The clear's mark goes with a re-arm (tmux's new size: the reprint is still to come) and with a new resize,
    /// as does an update that already ended; a clear hold starts with it. A clear during a pane switch's hold marks
    /// nothing.
    func testARearmOrANewResizeForgetsTheClear() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.clear, at: at(0))
        settle.noteOutput(at: at(20))
        settle.rearm(at: at(40))
        settle.noteOutput(at: at(60))
        XCTAssertFalse(settle.noteSynchronizedUpdateEnded(at: at(70)), "the re-arm forgot the clear")
        settle.noteClear()
        settle.noteOutput(at: at(90))
        XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(100)))
        settle.begin(.resize, at: at(120))
        XCTAssertEqual(settle.deadline, at(240), "quiet from the resize, not the update's end")
        settle.noteOutput(at: at(130))
        XCTAssertFalse(settle.noteSynchronizedUpdateEnded(at: at(140)), "the new resize forgot the clear")
        settle.noteClear()
        settle.noteOutput(at: at(160))
        XCTAssertTrue(settle.noteSynchronizedUpdateEnded(at: at(170)))
        XCTAssertEqual(settle.expire(at: at(220))?.ending, .synced)

        var rearmed = GhosttyRedrawSettle()
        rearmed.begin(.clear, at: at(0))
        rearmed.noteOutput(at: at(20))
        rearmed.noteSynchronizedUpdateEnded(at: at(30))
        rearmed.rearm(at: at(40))
        XCTAssertEqual(rearmed.deadline, at(640), "armed again")

        var switched = GhosttyRedrawSettle()
        switched.begin(.paneSwitch, at: at(0))
        switched.noteClear()
        switched.noteOutput(at: at(20))
        XCTAssertFalse(switched.noteSynchronizedUpdateEnded(at: at(30)))
    }

    /// An update's end can't carry a hold past its caps.
    func testAnUpdateEndingNearTheCapEndsAtTheCap() {
        var settle = GhosttyRedrawSettle()
        settle.begin(.clear, at: at(0))
        for ms in stride(from: 20, through: 2980, by: 40) { settle.noteOutput(at: at(ms)) }
        settle.noteSynchronizedUpdateEnded(at: at(2990))
        XCTAssertEqual(settle.deadline, at(0) + GhosttyRedrawSettle.burstCap)
        XCTAssertEqual(settle.expire(at: at(3000))?.ending, .cap)
    }
}

/// Whether a switch to a pane waits for its program to reprint at the size tmux gave it for the switch.
@MainActor
final class GhosttySwitchReprintPolicyTests: XCTestCase {
    private let start = ContinuousClock.now

    private func summary(
        _ ending: GhosttyRedrawSettle.Ending, firstOutput: Duration? = nil, awaited: Bool = true
    ) -> GhosttyRedrawSettle.Summary {
        .init(
            cause: .resize, ending: ending, duration: .milliseconds(600), outputs: firstOutput == nil ? 0 : 1,
            firstOutput: firstOutput, start: start, awaitedResizeReprint: awaited
        )
    }

    /// A shell at its prompt doesn't reprint for a size, from its first switch on, whatever its name's form.
    func testAShellNeverWaits() {
        for name in ["zsh", "-bash", "/bin/sh", "fish", "dash", "ksh", "tcsh", "nu"] {
            var policy = GhosttySwitchReprintPolicy()
            policy.noteProgram(name)
            XCTAssertFalse(policy.awaitsReprint(isOnAlternateScreen: false), name)
        }
    }

    /// A pane on its alternate screen runs a full-screen program, which redraws for a size, whatever tmux last named.
    func testAPaneOnItsAlternateScreenWaits() {
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("zsh")
        XCTAssertTrue(policy.awaitsReprint(isOnAlternateScreen: true))
    }

    /// Any other program, or one not yet known, waits until a hold sees it not reprint.
    func testAnUnknownProgramWaits() {
        XCTAssertTrue(GhosttySwitchReprintPolicy().awaitsReprint(isOnAlternateScreen: false))
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("pi")
        XCTAssertTrue(policy.awaitsReprint(isOnAlternateScreen: false))
    }

    /// A program a resize's hold saw not reprint doesn't hold the next switch; one that reprints still does.
    func testAProgramLearnsWhetherItReprints() {
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("tail")
        policy.noteHoldEnded(summary(.noOutput), changedWidth: true)
        XCTAssertEqual(policy.reprints, false)
        XCTAssertFalse(policy.awaitsReprint(isOnAlternateScreen: false))
        policy.noteHoldEnded(summary(.quiet, firstOutput: .milliseconds(300)), changedWidth: true)
        XCTAssertEqual(policy.reprints, true)
        XCTAssertTrue(policy.awaitsReprint(isOnAlternateScreen: false))
    }

    /// Claude Code (Ink) draws nothing for a new height alone: a resize's hold over one that saw no output doesn't
    /// teach that the program won't reprint, or a switch, which widens the pane, would never wait for its reprint.
    func testANewHeightAloneTeachesNothing() {
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("claude")
        policy.noteHoldEnded(summary(.noOutput), changedWidth: false)
        XCTAssertNil(policy.reprints)
        XCTAssertTrue(policy.awaitsReprint(isOnAlternateScreen: false))
        policy.noteHoldEnded(summary(.quiet, firstOutput: .milliseconds(30)), changedWidth: false)
        XCTAssertEqual(policy.reprints, true, "output after a new height still tells it reprints")
    }

    /// A hold that didn't wait for a reprint, or that input or the app leaving ended, teaches nothing.
    func testOnlyAHoldThatWaitedForAReprintTeaches() {
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("pi")
        policy.noteHoldEnded(summary(.quiet, awaited: false), changedWidth: true)
        policy.noteHoldEnded(summary(.input), changedWidth: true)
        policy.noteHoldEnded(summary(.inactive), changedWidth: true)
        XCTAssertNil(policy.reprints)
        XCTAssertTrue(policy.awaitsReprint(isOnAlternateScreen: false))
    }

    /// A new program in the pane forgets what the old one did; the same name again keeps it.
    func testANewProgramForgetsWhetherTheOldOneReprinted() {
        var policy = GhosttySwitchReprintPolicy()
        policy.noteProgram("tail")
        policy.noteHoldEnded(summary(.noOutput), changedWidth: true)
        policy.noteProgram("tail")
        XCTAssertEqual(policy.reprints, false)
        policy.noteProgram("pi")
        XCTAssertNil(policy.reprints)
        XCTAssertTrue(policy.awaitsReprint(isOnAlternateScreen: false))
    }
}
