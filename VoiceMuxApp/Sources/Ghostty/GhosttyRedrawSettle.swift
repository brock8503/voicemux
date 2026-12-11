import Foundation

/// When a pane's held frame gives way to its live terminal after a full redraw.
///
/// A resize, or a pane switch that resizes, makes full-screen programs (Claude Code, say) clear and reprint
/// their screen, and every frame of that would show. The pane holds its last good frame over the terminal
/// instead, and lets it go once output has been quiet for `quietWindow`, or as soon as the user types.
///
/// A `resize` or `clear` hold is armed until its first output: it waits up to `firstOutputWait` for the program
/// to begin its reprint (tmux's takes a round trip), and counts quiet only from the output that follows. It ends
/// at `cap` once output has slowed, or after `burstCap` whatever output does. A `paneSwitch` or `anchorSearch`
/// hold counts quiet from its start and ends after `shortCap` at most. Ordinary output never starts a hold.
///
/// A `paneSwitch` hold over a pane tmux resized for the switch waits for that pane's reprint as a `resize` hold
/// does: a zoomed window's hidden pane keeps its split width, and its program redraws its rows for the window's only
/// once it has the size, so until then the pane shows them wrapped at the split width. It waits `switchOutputWait`
/// for the program's first output, which the owner reports (`noteProgramOutput`): the pane's other changes then are
/// its recapture, not the reprint. The app shows a pane as soon as it is chosen, and over a slow link tmux's size for it
/// comes a round trip later: a switch's hold over a pane tmux is yet to widen waits for that size, and for the reprint
/// after it (`begin(awaitsSize:)`).
///
/// A program that draws its reprint inside a synchronized update (DEC mode 2026), as Ink does, has drawn all of it
/// when the update ends: a hold that waits for the reprint ends soon after (`noteSynchronizedUpdateEnded`), so
/// output faster than the quiet window (a spinner) doesn't keep it to the cap. An update the fork's render hold cut
/// off at its timeout goes on behind the frame: the hold re-arms and counts its caps again from the timeout, once
/// (`renderHoldTimedOut`), and the freeze the block caused, the render hold's and this hold's together, ends at
/// `totalFreezeCap` from the earlier of the block's begin and the hold's start at the latest.
/// Time is passed in, so the owner schedules the `deadline` and tests drive it.
struct GhosttyRedrawSettle {
    enum Cause: String, Equatable {
        case resize
        case paneSwitch = "pane_switch"
        /// A reconnect's held place looking for its rows, which moves the viewport (`GhosttyManagedSurface`).
        case anchorSearch = "anchor_search"
        /// A clear of the screen, whose reprint is still to come.
        case clear
    }

    enum Ending: String, Equatable {
        case quiet
        case cap
        /// An armed hold's `firstOutputWait` passed with no output: the reprint never came.
        case noOutput = "no_output"
        case input
        /// The app left the foreground, where a suspended app couldn't run the cap.
        case inactive
        /// A held place's search set its final position (`placed`): the frame is cut away, not crossfaded, since
        /// a crossfade would show the two positions over each other.
        case placed
        /// The program's synchronized update ended with the reprint drawn (`noteSynchronizedUpdateEnded`). The
        /// frame crossfades as at `quiet`: the reprint ends where the frame was, so no two positions show.
        case synced
        /// The hold reached `cap` still awaiting tmux's layout at the size the app sent (`begin(awaitsLayout:)`).
        case awaitingLayout = "awaiting_layout"
        /// A switch's hold over a pane whose program won't reprint ended once the pane took tmux's size for the
        /// switch (`noteSwitchSize`): Ghostty rewrapped its rows, and nothing more is coming.
        case sized
        /// A switch's hold over a full-screen program's pane ended at the program's repaint for the size: its clear
        /// on the alternate screen, then its output until the repaint was whole and paused (`noteFullScreenClear`,
        /// `noteFullScreenRepaintDrawn`).
        case repainted
        /// A switch's hold over a pane tmux paused ended once tmux continued it (`noteOutputResumed`): the client's
        /// recapture of the pane, at the size tmux gave it, is in.
        case recaptured
    }

    /// Whose frame a hold shows: the pane's own as it was (`current`), the leaving pane's over a switch to this one
    /// (`leaving`), or, over a switch to a full-screen program's pane, the frame that pane showed as it hid
    /// (`kept`).
    enum HeldFrame: String, Equatable {
        case current, leaving, kept
    }

    struct Summary: Equatable {
        let cause: Cause
        let ending: Ending
        let duration: Duration
        let outputs: Int
        /// From the hold's start to its first output: how long the program took to begin its redraw. Nil when
        /// none came.
        var firstOutput: Duration? = nil
        /// When the hold began, which a later resize during it doesn't move.
        let start: ContinuousClock.Instant
        /// Whether the hold waited for the program's reprint at a size tmux gave the pane: a `resize` hold, or a
        /// `paneSwitch` hold over a pane tmux resized for the switch. Its ending tells whether the program reprints
        /// for a resize (`GhosttySwitchReprintPolicy.noteHoldEnded`). A switch's hold whose size never came didn't.
        var awaitedResizeReprint = false
        /// Whose frame the hold showed.
        var heldFrame = HeldFrame.current
        /// Whether tmux paused the pane during the hold, so the client recaptured it: a reprint may have come in the
        /// recapture rather than as output (`GhosttySwitchReprintPolicy.noteHoldEnded`).
        var recaptured = false

        /// The summary of a hold that showed `heldFrame`.
        func showing(_ heldFrame: HeldFrame) -> Summary {
            var summary = self
            summary.heldFrame = heldFrame
            return summary
        }

        /// Whether the frame is cut away rather than crossfaded: a held place's search set the position under it, or
        /// input ended a search's hold, where the frame may show another position than the live terminal (a look's
        /// frame, the place before a move, a cleared place still to be put back), and a crossfade would show both.
        var cutsAway: Bool { ending == .placed || (cause == .anchorSearch && ending == .input) }

        /// How long the frame takes to fade out to the live terminal when it isn't cut away. A switch's frame is
        /// the pane left, not the arriving one: a crossfade would only show the two panes over each other, and adds
        /// to the switch's lag, so it gives way in two frames.
        var releaseFade: TimeInterval {
            cause == .paneSwitch ? GhosttyRedrawSettle.switchReleaseFade : GhosttyRedrawSettle.releaseFade
        }
    }

    /// How long a held frame fades out to the live terminal.
    static let releaseFade: TimeInterval = 0.12
    /// How long a switch's frame takes to give way to the arriving pane: two frames at 60 Hz.
    static let switchReleaseFade: TimeInterval = 2.0 / 60

    static let quietWindow: Duration = .milliseconds(120)
    /// How long an armed hold waits for its first output, counted from its start or its last resize.
    static let firstOutputWait: Duration = .milliseconds(600)
    /// When a `resize` or `clear` hold ends if output has slowed.
    static let cap: Duration = .milliseconds(2000)
    /// How long a hold from a client size the app sent waits for tmux's layout at that size (`awaitsLayout`), from
    /// when it was sent: tmux answers well within it when the size is ours, and when another client's size wins
    /// (`window-size latest`, another client active) no layout comes, so the frame isn't kept up to the cap.
    static let layoutWait: Duration = .seconds(1)
    /// When a `resize` or `clear` hold ends whatever output does.
    static let burstCap: Duration = .milliseconds(3000)
    /// After `cap`, output has slowed when fewer than `burstOutputs` came in the last `burstWindow`.
    static let burstWindow: Duration = .milliseconds(200)
    static let burstOutputs = 3
    /// The most a program's synchronized update can freeze a pane in all: the fork's render hold from when the block
    /// opened, and the hold over the rest of it after the render hold's timeout. A hold whose caps a timeout moved
    /// ends by then (from the earlier of the block's begin and the hold's start), on every path (armed, quiet, synced, cap).
    static let totalFreezeCap: Duration = .seconds(3)
    /// When a `paneSwitch` or `anchorSearch` hold ends at the latest, unless the switch waits for a reprint or a size.
    static let shortCap: Duration = .milliseconds(500)
    /// How long a switch's hold waits for the reprint of a pane tmux resized for the switch to begin, from its start
    /// or the size's arrival, or for the size of one that won't reprint. pi's began 800 ms after a tap on a phone.
    static let switchOutputWait: Duration = .seconds(1)
    /// A full-screen program's repaint that reached the pane's bottom (`TmuxClearScanner`) is whole once its output pauses this long: it
    /// draws every row at once, unlike Ink's paced reprint (`noteFullScreenRepaintDrawn`).
    static let repaintGap: Duration = .milliseconds(50)
    /// The longest a switch's hold waits after a full-screen program's repaint reached the bottom for its output to
    /// pause: the rest of the repaint comes with that row, and a program that draws without pause (10 frames a
    /// second, say) mustn't keep the frame up once it has.
    static let repaintLimit: Duration = .milliseconds(100)
    /// A full-screen program's repaint not seen to reach the bottom (one moving the cursor otherwise, or a cursor
    /// address the network split) is taken for whole once its output pauses this long: longer than the gaps a slow
    /// link leaves between the parts of one repaint (`noteFullScreenClear`).
    static let unfinishedRepaintGap: Duration = .milliseconds(250)
    /// The longest a switch's hold waits after a full-screen program's clear for a repaint not seen to reach the
    /// bottom.
    static let unfinishedRepaintLimit: Duration = .seconds(1)
    /// How late a clear's hop to main may be and still hold the frame (`TerminalPaneRenderer.noteCleared`). The layer
    /// shows a frame from before the clear until main applies the renderer's next one, but the renderer reuses its
    /// three buffers once the GPU is done with them, so a main thread blocked for a few frames after the feed can
    /// find the cleared screen drawn into the very surface it shows. Holding that would freeze a blank pane. The hop
    /// took 0 to 7 ms with main idle on the simulator; `pane.cleared` logs `late_ms` to tune this on a phone.
    static let clearHopLimit: Duration = .milliseconds(12)
    /// How long after a search's move, or a synchronized update's end, the frame stays, so the renderer has drawn
    /// the final position or the update's last frame under it: a few frames at 60 Hz.
    static let placeDelay: Duration = .milliseconds(50)

    private var start: ContinuousClock.Instant?
    /// What a `resize` or `clear` hold's caps count from: its start, or the render hold's timeout that moved them.
    private var capsFrom: ContinuousClock.Instant?
    /// Whether a render hold's timeout has moved this hold's caps, which it does once.
    private var capsMoved = false
    /// When a hold whose caps moved ends at the latest: `totalFreezeCap` after its block opened.
    private var freezeLimit: ContinuousClock.Instant?
    private var cause: Cause = .resize
    /// The resize or output the quiet window counts from.
    private var lastActivity: ContinuousClock.Instant?
    private var outputs = 0
    /// The last `burstOutputs` outputs, oldest first.
    private var recentOutputs: [ContinuousClock.Instant] = []
    private var firstOutput: Duration?
    /// When a held place's search set its final position: the hold ends `placeDelay` after it, whatever output does.
    private var placedAt: ContinuousClock.Instant?
    /// A cleared place awaited under the frame (`awaitPlace`): the hold lasts until it is placed (`place`), and the
    /// owner gives up on it at this time. Searches meanwhile don't end the hold.
    private var placeBy: ContinuousClock.Instant?
    /// When the program's synchronized update ended with the reprint: the hold ends `placeDelay` after it.
    private var syncedAt: ContinuousClock.Instant?
    /// When a full-screen program cleared its alternate screen to repaint it, during a switch's hold that waits for
    /// the reprint (`noteFullScreenClear`).
    private var repaintedAt: ContinuousClock.Instant?
    /// When that repaint reached the pane's bottom, or ended a synchronized update (`noteFullScreenRepaintDrawn`).
    private var repaintDrawnAt: ContinuousClock.Instant?
    /// When a switch's hold that doesn't wait for the reprint saw the pane take tmux's size for the switch: the hold
    /// ends `placeDelay` after it, once the renderer has drawn the rows at that size (`noteSwitchSize`).
    private var sizedAt: ContinuousClock.Instant?
    /// Whether the reprint's clear has reached the hold: a `clear` hold starts with it, and a `resize` hold gets it
    /// from the clear the program's reprint begins with (`noteClear`). Until then the program draws at the old size
    /// (a spinner, say, before tmux's size arrives or while the program waits to reprint), and its updates' ends
    /// aren't the reprint's.
    private var sawClear = false
    /// Whether the hold waits for tmux's layout at a client size the app sent, which `rearm` brings: until then the
    /// surface is still tmux's old size, which the new view crops, so only input or `cap` ends the hold.
    private var awaitsLayout = false
    /// When the size the hold awaits the layout of was sent.
    private var layoutAwaitedSince: ContinuousClock.Instant?
    /// A `paneSwitch` hold waits for the reprint of a pane tmux resized for the switch.
    private var awaitsSwitchReprint = false
    /// The pane's changes aren't counted until its program's first output (`noteProgramOutput`): a switch's
    /// recapture of the pane isn't its reprint.
    private var awaitsProgramOutput = false
    /// A switch's hold waits for tmux's size for the arriving pane: a `rearm` brings it before the reprint, or, for a
    /// pane that won't reprint, `noteSwitchSize`, which a slow link brings a round trip after the switch.
    private var awaitsSwitchSize = false
    /// tmux paused the arriving pane during a switch's hold, and hasn't continued it (`noteOutputPaused`): the pane
    /// shows its screen from before the pause, at the width it had in the split, until the recapture is in.
    private var awaitsRecapture = false
    /// When tmux continued the pane a switch's hold saw paused: the hold ends `placeDelay` after it at the earliest.
    private var recapturedAt: ContinuousClock.Instant?
    /// Whether tmux paused the pane during the hold.
    private var sawPause = false

    var isHolding: Bool { start != nil }

    /// When the current hold began; nil when none is held.
    var holdStart: ContinuousClock.Instant? { start }

    /// When the freeze a block caused began, counting the hold's frame, shown from the hold's start, and the render
    /// hold, from the block's begin: the earlier of the two.
    static func freezeBegan(
        holdStart: ContinuousClock.Instant?,
        blockBegan: ContinuousClock.Instant
    ) -> ContinuousClock.Instant {
        min(holdStart ?? blockBegan, blockBegan)
    }

    /// What the current hold is for; nil when none is held.
    var holdCause: Cause? { start == nil ? nil : cause }

    /// Whether the hold waits for the reprint (`resize` and `clear`, and a switch to a pane tmux resized) rather
    /// than counting quiet from its start.
    private var waitsForReprint: Bool { cause == .resize || cause == .clear || awaitsSwitchReprint }

    /// How long an armed hold waits for its first output.
    private var outputWait: Duration { awaitsSwitchReprint ? Self.switchOutputWait : Self.firstOutputWait }

    /// Whether a hold that waits for the reprint has seen none of it yet.
    private var isArmed: Bool { start != nil && waitsForReprint && outputs == 0 }

    /// When the hold ends if nothing more happens: `placeDelay` after a search's final position was set; for an
    /// armed hold, `firstOutputWait` after its start or last resize; otherwise a quiet window after the last
    /// resize or output. All of them bounded by the cause's cap, which after `cap` waits for a burst to slow.
    var deadline: ContinuousClock.Instant? {
        guard let uncapped = uncappedDeadline else { return nil }
        guard capsMoved, let freezeLimit else { return uncapped }
        return min(uncapped, freezeLimit)
    }

    /// A switch's hold over a paused pane lasts until tmux continues it, to `cap` at most, and then `placeDelay` more
    /// at least, so the renderer has drawn the recapture.
    private var uncappedDeadline: ContinuousClock.Instant? {
        guard let capsFrom else { return nil }
        if awaitsRecapture { return capsFrom + Self.cap }
        guard let deadline = deadlineIgnoringRecapture else { return nil }
        return recaptureEnd.map { max(deadline, $0) } ?? deadline
    }

    /// When the hold ends once the pane's recapture is in: `placeDelay` after tmux continued it.
    private var recaptureEnd: ContinuousClock.Instant? { recapturedAt.map { $0 + Self.placeDelay } }

    private var deadlineIgnoringRecapture: ContinuousClock.Instant? {
        guard let start, let lastActivity, let capsFrom else { return nil }
        guard waitsForReprint else {
            if let placeBy { return placedAt.map { $0 + Self.placeDelay } ?? placeBy }
            if let placedAt { return min(placedAt + Self.placeDelay, start + Self.shortCap) }
            if awaitsSwitchSize { return sizedAt.map { $0 + Self.placeDelay } ?? start + Self.switchOutputWait }
            let quiet = min(lastActivity + Self.quietWindow, start + Self.shortCap)
            return sizedAt.map { min(quiet, $0 + Self.placeDelay) } ?? quiet
        }
        if awaitsLayout {
            let layoutBy = (layoutAwaitedSince ?? capsFrom) + Self.layoutWait
            return min(layoutBy, capsFrom + Self.cap)
        }
        if isArmed { return min(lastActivity + outputWait, capsFrom + Self.cap) }
        if let repaint = repaintEnd { return min(repaint, capsFrom + Self.cap) }
        let synced = syncedAt.map { $0 + Self.placeDelay }
        // Caps a render hold's timeout moved end at `cap` from it: the frame has already been up for the timeout.
        guard !capsMoved else {
            let end = min(lastActivity + Self.quietWindow, capsFrom + Self.cap)
            return synced.map { min(end, $0) } ?? end
        }
        var end = min(lastActivity + Self.quietWindow, capsFrom + Self.burstCap)
        if recentOutputs.count == Self.burstOutputs, let oldest = recentOutputs.first {
            end = min(end, max(capsFrom + Self.cap, oldest + Self.burstWindow))
        } else {
            end = min(end, capsFrom + Self.cap)
        }
        return synced.map { min(end, $0) } ?? end
    }

    /// When a full-screen program's repaint ends: once drawn to the bottom, a `repaintGap` after its last output
    /// since, or `repaintLimit` after; before that, an `unfinishedRepaintGap` after its last output since its clear,
    /// or `unfinishedRepaintLimit` after the clear. Nil until the clear.
    private var repaintEnd: ContinuousClock.Instant? {
        guard let repaintedAt, let lastActivity else { return nil }
        if let repaintDrawnAt {
            return min(max(lastActivity, repaintDrawnAt) + Self.repaintGap, repaintDrawnAt + Self.repaintLimit)
        }
        return min(
            max(lastActivity, repaintedAt) + Self.unfinishedRepaintGap, repaintedAt + Self.unfinishedRepaintLimit
        )
    }

    /// Whether a clear found at `scannedAt`, on the controller's queue, reached main at `now` soon enough that the
    /// frame on screen is still from before it.
    static func isClearHopOnTime(
        scannedAt: ContinuousClock.Instant,
        at now: ContinuousClock.Instant,
        limit: Duration = clearHopLimit
    ) -> Bool {
        now - scannedAt <= limit
    }

    /// Holds from a resize or a pane switch. True when this starts a hold, so its frame should be taken; a
    /// resize during a hold keeps the frame and start it has, and waits for quiet again, and for another reprint.
    /// Nothing holds while the app isn't active: nobody sees the redraw, and a suspended app couldn't end the hold
    /// at its cap. A resize waits for its reprint's clear (`noteClear`); a clear is one. A resize from a client size
    /// the app sent `awaitsLayout`: the hold, new or already up, also waits for tmux's layout at that size (`rearm`).
    /// A new `paneSwitch` hold `awaitsReprint` when tmux resized the arriving pane for the switch, or `awaitsSize` too
    /// when tmux is yet to: the size then comes with a `rearm`, and the hold waits for the reprint from there.
    @discardableResult
    mutating func begin(
        _ cause: Cause, at now: ContinuousClock.Instant, isSceneActive: Bool = true, awaitsLayout: Bool = false,
        awaitsReprint: Bool = false, awaitsSize: Bool = false
    ) -> Bool {
        guard isSceneActive else { return false }
        lastActivity = now
        if cause == .resize || cause == .clear {
            syncedAt = nil
            sawClear = cause == .clear
        }
        defer {
            if awaitsLayout, cause == .resize, start != nil, waitsForReprint {
                self.awaitsLayout = true
                layoutAwaitedSince = now
            }
        }
        guard start == nil else { return false }
        start = now
        capsFrom = now
        capsMoved = false
        freezeLimit = nil
        self.cause = cause
        outputs = 0
        recentOutputs = []
        firstOutput = nil
        placedAt = nil
        placeBy = nil
        sizedAt = nil
        awaitsRecapture = false
        recapturedAt = nil
        sawPause = false
        if cause == .paneSwitch, awaitsReprint { awaitSwitchReprint() }
        awaitsSwitchSize = cause == .paneSwitch && awaitsSize
        return true
    }

    /// tmux paused the pane's output during a switch's hold over it, so the client recaptures it: tmux widened the
    /// pane for the switch, or it fell behind. Until tmux continues it the pane shows its screen from before the pause,
    /// which for a pane widened from a split is its rows at the split's width, so neither quiet nor the pane's new
    /// size ends the hold; `cap` does, and input. True when the hold now waits for the recapture. False, and nothing
    /// changes, for any other hold, or none.
    @discardableResult
    mutating func noteOutputPaused() -> Bool {
        guard start != nil, cause == .paneSwitch else { return false }
        awaitsRecapture = true
        sawPause = true
        recapturedAt = nil
        return true
    }

    /// tmux continued the paused pane (`%continue`): the client's recapture, which ends with the continue, is in. The
    /// hold ends `placeDelay` from now at the earliest, once the renderer has drawn it, or later as it would have
    /// without the pause (a reprint still to come, say). False when no hold awaits a recapture.
    @discardableResult
    mutating func noteOutputResumed(at now: ContinuousClock.Instant) -> Bool {
        guard start != nil, awaitsRecapture else { return false }
        awaitsRecapture = false
        recapturedAt = now
        return true
    }

    /// The switch's hold waits for the arriving pane's reprint from now: armed, with none of the pane's changes
    /// counted until its program's output.
    private mutating func awaitSwitchReprint() {
        awaitsSwitchReprint = true
        awaitsProgramOutput = true
        syncedAt = nil
        repaintedAt = nil
        repaintDrawnAt = nil
        sawClear = false
    }

    /// tmux's new size reached the pane during a hold that waits for the reprint: the hold goes back to armed, with
    /// no output seen, and waits `firstOutputWait` from now for the reprint, which the program starts only once it
    /// has the size. Output before it (a frame of the old screen, or the pane's own resize) isn't the reprint. The
    /// hold keeps its start, so its caps still count from there. A `paneSwitch` hold that didn't wait for the reprint
    /// does from now: the size is the arriving pane's, come after the switch, unless `switchAwaitsReprint` is false
    /// (the pane's program won't reprint for it, `GhosttySwitchReprintPolicy`). False, and nothing changes, for an
    /// `anchorSearch` hold, a `paneSwitch` hold that doesn't wait for the reprint, or when none is held.
    @discardableResult
    mutating func rearm(at now: ContinuousClock.Instant, switchAwaitsReprint: Bool = true) -> Bool {
        if start != nil, cause == .paneSwitch, !awaitsSwitchReprint {
            guard switchAwaitsReprint else { return false }
            awaitSwitchReprint()
        }
        guard start != nil, waitsForReprint else { return false }
        awaitsSwitchSize = false
        lastActivity = now
        outputs = 0
        recentOutputs = []
        firstOutput = nil
        syncedAt = nil
        repaintedAt = nil
        repaintDrawnAt = nil
        sawClear = false
        awaitsLayout = false
        layoutAwaitedSince = nil
        return true
    }

    /// The pane's output cleared its screen and history during a hold that waits for the reprint: the program's
    /// reprint begins (Ink's, and Claude Code's, start with that clear), so the end of the update it is drawn in is
    /// the reprint's end (`noteSynchronizedUpdateEnded`). An update that already ended doesn't count for it.
    mutating func noteClear() {
        guard start != nil, waitsForReprint else { return }
        sawClear = true
        syncedAt = nil
    }

    /// The program ended a synchronized update (DEC mode 2026) in the pane's output. When the update drew the reprint
    /// a hold waits for, the reprint is whole: if the clear was inside the update, its end is the reprint's; if not,
    /// an update that ends after output reached the hold comes after the reprint anyway. The hold then ends
    /// `placeDelay` from now, once the renderer has drawn the update's last frame, whatever output follows. True when
    /// it does. False, and nothing changes, before the reprint's clear reached the hold (a resize's frames at the old
    /// size, before tmux's size or while the program waits to reprint), before any output reached it (an update from
    /// before the clear), for a hold that doesn't wait for the reprint, or for none. A resize whose reprint has no
    /// clear ends at quiet or the cap instead. After a full-screen program's clear, the update's end marks its repaint
    /// drawn instead (`noteFullScreenRepaintDrawn`).
    @discardableResult
    mutating func noteSynchronizedUpdateEnded(at now: ContinuousClock.Instant) -> Bool {
        if repaintedAt != nil { return noteFullScreenRepaintDrawn(at: now) }
        guard start != nil, waitsForReprint, sawClear, outputs > 0, syncedAt == nil else { return false }
        syncedAt = now
        return true
    }

    /// The fork's render hold over the pane timed out at `now`, while this hold covers it: the program's
    /// synchronized update is still being drawn, and what the render hold kept back draws from now. A hold that waits
    /// for the reprint goes back to armed for the rest of the update, and its caps count from now, so the update's
    /// rest stays behind the frame however long the hold has run. It then ends at `cap` from now at the latest,
    /// with no `burstCap`: the frame has already been up for the render hold's timeout. All of it is bounded by
    /// `totalFreezeCap` from the earlier of `blockBegan`, when the block opened, and the hold's start: a timeout heard of after that leaves a deadline
    /// already past, so the hold ends at once. The caps move once a hold, so a program that keeps
    /// leaving its updates open can't hold the frame for long. The hold keeps its start and cause. False, and nothing
    /// changes, for a hold that doesn't wait for the reprint, one whose caps already moved, or none.
    @discardableResult
    mutating func renderHoldTimedOut(at now: ContinuousClock.Instant, blockBegan: ContinuousClock.Instant) -> Bool {
        guard start != nil, waitsForReprint, !capsMoved else { return false }
        capsMoved = true
        freezeLimit = Self.freezeBegan(holdStart: start, blockBegan: blockBegan) + Self.totalFreezeCap
        capsFrom = now
        lastActivity = now
        outputs = 0
        recentOutputs = []
        syncedAt = nil
        return true
    }

    /// A held place's search ended, on a hold it began (`anchorSearch`; any other hold goes on as it would). When it
    /// moved the viewport the hold ends `placeDelay` from now, once the final position has been drawn under it;
    /// when it didn't, the screen already shows the place, and the hold ends now. Either way the frame is cut away.
    /// A hold awaiting a place (`awaitPlace`) ignores it: only `place` ends that one.
    mutating func placed(moved: Bool, at now: ContinuousClock.Instant) -> Summary? {
        guard start != nil, cause == .anchorSearch, placeBy == nil else { return nil }
        guard moved else { return end(.placed, at: now) }
        placedAt = now
        return nil
    }

    /// When the owner gives up on the place this hold awaits; nil when it awaits none, or it has been placed.
    var placeDeadline: ContinuousClock.Instant? { placedAt == nil ? placeBy : nil }

    /// A place cleared by the pane's program (`GhosttyManagedSurface`) is looked for under this hold, a search's, and
    /// its rows may still be on their way: the frame stays past `shortCap`, through searches that don't find them,
    /// until `place`. The owner gives up on the rows at `by`, and calls `place` for where it leaves the viewport then.
    /// Called again, it moves that time. Nothing changes for any other hold.
    mutating func awaitPlace(by: ContinuousClock.Instant) {
        guard start != nil, cause == .anchorSearch, placedAt == nil else { return }
        placeBy = by
    }

    /// The awaited place is set: the hold ends `placeDelay` from now, once it has been drawn, and the frame is cut
    /// away. Later searches don't move that.
    mutating func place(at now: ContinuousClock.Instant) {
        guard start != nil, placeBy != nil, placedAt == nil else { return }
        placedAt = now
    }

    /// The pane's terminal changed. Only a hold counts it; ordinary output never starts one. A switch's hold waiting
    /// for the program's output doesn't count it yet.
    mutating func noteOutput(at now: ContinuousClock.Instant) {
        guard let start, !awaitsProgramOutput else { return }
        if firstOutput == nil { firstOutput = now - start }
        outputs += 1
        recentOutputs.append(now)
        if recentOutputs.count > Self.burstOutputs { recentOutputs.removeFirst() }
        lastActivity = now
    }

    /// The pane took tmux's size for the switch, during a switch's hold that doesn't wait for the pane's reprint (its
    /// program won't reprint, `GhosttySwitchReprintPolicy`): the hold ends `placeDelay` from now, once the rows
    /// Ghostty rewrapped at the size are drawn, whatever output follows. False when no such hold is up.
    @discardableResult
    mutating func noteSwitchSize(at now: ContinuousClock.Instant) -> Bool {
        guard start != nil, cause == .paneSwitch, !awaitsSwitchReprint else { return false }
        sizedAt = now
        return true
    }

    /// The pane's program sent output after the switch to it: the reprint a switch's hold waits for begins, and the
    /// pane's changes count from here. Nothing changes for any other hold, which counts the change that brings it.
    mutating func noteProgramOutput(at now: ContinuousClock.Instant) {
        guard start != nil, awaitsProgramOutput else { return }
        awaitsProgramOutput = false
        noteOutput(at: now)
    }

    /// A full-screen program cleared its alternate screen during a switch's hold that waits for the pane's reprint:
    /// its repaint at the size tmux gave the pane begins. Until it is drawn (`noteFullScreenRepaintDrawn`) the hold
    /// ends once that output pauses for `unfinishedRepaintGap`, or `unfinishedRepaintLimit` from now. The clear is
    /// the program's output. False, and nothing changes, for any other hold, or after a clear already noted.
    @discardableResult
    mutating func noteFullScreenClear(at now: ContinuousClock.Instant) -> Bool {
        guard start != nil, awaitsSwitchReprint, repaintedAt == nil else { return false }
        if awaitsProgramOutput { noteProgramOutput(at: now) } else { noteOutput(at: now) }
        repaintedAt = now
        return true
    }

    /// The full-screen program's repaint after its clear reached the pane's bottom, or ended a synchronized update:
    /// its screen is whole, however the network split it. The hold ends once its output pauses for `repaintGap`, or
    /// `repaintLimit` from now, so a program that draws without pause doesn't keep the frame. False, and nothing
    /// changes, before the clear (`noteFullScreenClear`), once already drawn, or for any other hold.
    @discardableResult
    mutating func noteFullScreenRepaintDrawn(at now: ContinuousClock.Instant) -> Bool {
        guard start != nil, awaitsSwitchReprint, repaintedAt != nil, repaintDrawnAt == nil else { return false }
        repaintDrawnAt = now
        return true
    }

    /// Typing shows the live terminal at once, so the hold never delays an echo.
    mutating func noteInput(at now: ContinuousClock.Instant) -> Summary? {
        end(.input, at: now)
    }

    /// The app left the foreground: the hold ends at once.
    mutating func endForInactiveScene(at now: ContinuousClock.Instant) -> Summary? {
        end(.inactive, at: now)
    }

    /// Ends the hold once its deadline has passed.
    mutating func expire(at now: ContinuousClock.Instant) -> Summary? {
        guard let start, let capsFrom, let deadline, now >= deadline else { return nil }
        if awaitsRecapture { return end(.cap, at: now) }
        if let recaptureEnd, deadlineIgnoringRecapture.map({ $0 <= recaptureEnd }) == true {
            return end(.recaptured, at: now)
        }
        if placedAt != nil { return end(.placed, at: now) }
        guard waitsForReprint else {
            if let sizedAt, now >= sizedAt + Self.placeDelay { return end(.sized, at: now) }
            return end(now >= start + Self.shortCap ? .cap : .quiet, at: now)
        }
        if capsMoved, let freezeLimit, now >= freezeLimit { return end(.cap, at: now) }
        if awaitsLayout { return end(.awaitingLayout, at: now) }
        if now >= capsFrom + Self.burstCap { return end(.cap, at: now) }
        if isArmed { return end(now >= capsFrom + Self.cap ? .cap : .noOutput, at: now) }
        if let repaintEnd, now >= repaintEnd { return end(.repainted, at: now) }
        if let syncedAt, now >= syncedAt + Self.placeDelay { return end(.synced, at: now) }
        if let lastActivity, now >= lastActivity + Self.quietWindow { return end(.quiet, at: now) }
        return end(.cap, at: now)
    }

    private mutating func end(_ ending: Ending, at now: ContinuousClock.Instant) -> Summary? {
        guard let start else { return nil }
        let summary = Summary(
            cause: cause, ending: ending, duration: now - start, outputs: outputs, firstOutput: firstOutput,
            start: start, awaitedResizeReprint: cause == .resize || (awaitsSwitchReprint && !awaitsSwitchSize),
            recaptured: sawPause
        )
        self.start = nil
        capsFrom = nil
        freezeLimit = nil
        lastActivity = nil
        recentOutputs = []
        placedAt = nil
        placeBy = nil
        syncedAt = nil
        repaintedAt = nil
        repaintDrawnAt = nil
        sizedAt = nil
        sawClear = false
        awaitsLayout = false
        layoutAwaitedSince = nil
        awaitsSwitchReprint = false
        awaitsProgramOutput = false
        awaitsSwitchSize = false
        awaitsRecapture = false
        recapturedAt = nil
        sawPause = false
        return summary
    }
}

#if DEBUG
/// For the redraw tests (DEBUG, under UI testing): how far the top row a scrolled-up pane showed moved across a
/// full clear and the reprint after it, which a later phase holds to 0 (`redraw.position`).
///
/// While the pane is scrolled up, its top rows are kept whenever its offset changes; a clear shows as the history
/// shrinking. The clear is measured once the history is back to what it held (the reprint is done), or after
/// `cap` when it never is. The owner reads the rows and schedules the measurement, so time and text come in.
struct GhosttyRedrawPositionProbe {
    /// A clear being reprinted: the rows the pane showed before it, and where it was.
    struct Clear: Equatable {
        let id: Int
        let topRows: [String]
        let rowsAboveBottom: UInt64
        let total: UInt64
        let at: ContinuousClock.Instant
        var isRegained = false
    }

    enum Step: Equatable {
        case none
        /// The pane is scrolled up at another offset: keep its top rows.
        case capture
        /// A clear started; measure it after `cap` if the history doesn't come back first.
        case cleared(Int)
        /// The history is back: measure the clear now.
        case regained(Int)
    }

    /// How many top rows are kept, so a row that moved up a little is still found on screen.
    static let rowCount = 3
    /// How long after a clear it is measured when its history never comes back, in seconds.
    static let cap: TimeInterval = 5

    private(set) var topRows: [String] = []
    private var capturedOffset: UInt64?
    private(set) var clear: Clear?
    private var clears = 0

    mutating func observe(
        from old: GhosttySurfaceScrollState,
        to new: GhosttySurfaceScrollState,
        at now: ContinuousClock.Instant
    ) -> Step {
        if var clear {
            guard !clear.isRegained, new.total >= clear.total else { return .none }
            clear.isRegained = true
            self.clear = clear
            return .regained(clear.id)
        }
        if new.total < old.total, capturedOffset != nil, !topRows.isEmpty {
            clears += 1
            clear = Clear(id: clears, topRows: topRows, rowsAboveBottom: old.rowsAboveBottom, total: old.total, at: now)
            return .cleared(clears)
        }
        guard new.rowsAboveBottom > 0 else {
            topRows = []
            capturedOffset = nil
            return .none
        }
        return new.offset == capturedOffset ? .none : .capture
    }

    mutating func capture(_ rows: [String], offset: UInt64) {
        topRows = Array(rows.prefix(Self.rowCount))
        capturedOffset = offset
    }

    /// Ends clear `id`, if it is the one being reprinted, and returns it.
    mutating func finish(_ id: Int) -> Clear? {
        guard let clear, clear.id == id else { return nil }
        self.clear = nil
        topRows = []
        capturedOffset = nil
        return clear
    }

    /// The rows `topRows`' text moved down the screen to reach `rows` (negative up), the nearest match of any of
    /// them; nil when none is on screen. Blank rows don't count.
    static func moved(from topRows: [String], to rows: [String]) -> Int? {
        var best: Int?
        for (index, row) in topRows.enumerated() where !row.isEmpty {
            for (shown, text) in rows.enumerated() where text == row {
                let moved = shown - index
                if best.map({ abs(moved) < abs($0) }) ?? true { best = moved }
            }
        }
        return best
    }
}
#endif

/// Whether a pane's program reprints its screen when tmux gives the pane a new size, so a switch to the pane waits
/// for that reprint (`GhosttyRedrawSettle.awaitsSwitchReprint`). A full-screen program redraws for the size; a shell
/// at its prompt, or any program on the primary screen that only prints lines, doesn't, and Ghostty rewraps the
/// pane's rows itself, so the switch shows the pane as soon as the size reaches it. Waiting for a reprint that never
/// comes held a shell pane for a second (`switchOutputWait`) on a phone.
///
/// A pane on its alternate screen waits. Otherwise a shell (`AgentApprovalPolicy.isShell`) doesn't; any other
/// program waits unless a hold over an earlier size saw it not reprint, and the pane forgets what it saw when its
/// program changes. pi and Claude Code (Ink) reprint on the primary screen, so they wait from their first switch.
struct GhosttySwitchReprintPolicy: Equatable {
    /// The pane's foreground program, as tmux names it (`#{pane_current_command}`); nil until known.
    private(set) var program: String?
    /// Whether the program reprinted for the last size a hold waited over; nil until a hold saw one.
    private(set) var reprints: Bool?

    /// The pane's program is `name`: a new one forgets whether the old one reprinted.
    mutating func noteProgram(_ name: String?) {
        guard name != program else { return }
        program = name
        reprints = nil
    }

    /// A hold over the pane ended: one that waited for a reprint at tmux's new size tells whether the program
    /// reprints. Output tells that it does; the wait running out with none, that it doesn't, but only over a size that
    /// `changedWidth`: Claude Code (Ink) draws nothing for a new height alone, and a switch, which widens the pane, would
    /// then never wait for its reprint. Nor during a hold over a pane tmux paused: the client's recapture can hold the
    /// reprint, which then never comes as output (Claude Code's, on a phone, behind a recapture of 1 s). A hold the
    /// user's input or the app leaving the foreground ended tells nothing.
    mutating func noteHoldEnded(_ summary: GhosttyRedrawSettle.Summary, changedWidth: Bool) {
        guard summary.awaitedResizeReprint else { return }
        if summary.firstOutput != nil {
            reprints = true
        } else if summary.ending == .noOutput, changedWidth, !summary.recaptured {
            reprints = false
        }
    }

    /// Whether a switch to the pane waits for its program to reprint at the size tmux gave it for the switch.
    func awaitsReprint(isOnAlternateScreen: Bool) -> Bool {
        if isOnAlternateScreen { return true }
        if AgentApprovalPolicy.isShell(program) { return false }
        return reprints ?? true
    }
}
