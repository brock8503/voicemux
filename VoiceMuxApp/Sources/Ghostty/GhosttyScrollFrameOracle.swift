#if DEBUG
import Foundation

/// One display frame of the focused pane as the scroll soak sees it (`GhosttyScrollFrameProbe`): where the picture
/// on screen is, and what the user was doing then. While a frame is held over the pane the picture fields keep the
/// values from before the hold, as the user sees the held image, not the terminal under it.
struct GhosttyScrollFrame: Equatable, Sendable {
    /// Where the picture's top is.
    enum Region: String, Sendable {
        /// The visible rows end at the live bottom.
        case bottom
        /// Above the bottom, in the tall screen's live grid, which the program's output still moves.
        case grid
        /// In the history, above the live screen, where output must not move the picture.
        case history
    }

    /// Seconds, any clock.
    var time: Double
    /// The number of the numbered line at the top of the picture (the simulated server's `pane N line K`), or nil when
    /// the top row has none.
    var topLine: Int?
    /// The picture's top, in rows from the top of the history, fractions included.
    var fromTop: Double
    var region: Region
    /// Visible rows that are blank, and visible rows in all.
    var blankRows: Int
    var visibleRows: Int
    /// A finger is on the pane's scroll (tracking or dragging).
    var touching = false
    /// A fling is coasting.
    var decelerating = false
    /// Something the user did that moves the picture by design, other than a scroll: the keyboard coming or going.
    var userMoving = false
    /// A move the app documents as its own, such as the windows' size changing.
    var reflowing = false
    /// A frame is held over the pane.
    var held = false
    /// On a full-screen program's alternate screen (`SimulatedTmuxServer.alternateTopMarker`), how many rows its first row is below the
    /// picture's top: 0 when it is laid out right; nil off the alternate screen.
    var alternateTopRow: Int?
    /// For the report: the tall grid's travel and the keyboard's slide, in points.
    var travel: Double = 0
    var slide: Double = 0
    /// For the report: Ghostty's own viewport row (its live scroll state, which `fromTop`'s cached one follows a main
    /// turn later), and how many times the app has moved Ghostty's viewport.
    var liveOffset: UInt64?
    var viewportSets = 0

    var isUserActive: Bool { touching || decelerating || userMoving }

    /// One line for a report: `t=12.345 history top=812 from=790.0 blank=0/44 T D U R H`.
    var summary: String {
        let flags = [(touching, "T"), (decelerating, "D"), (userMoving, "U"), (reflowing, "R"), (held, "H")]
            .filter(\.0).map(\.1).joined(separator: " ")
        return String(format: "t=%.3f ", time) + "\(region.rawValue) top=\(topLine.map(String.init) ?? "-") "
            + String(format: "from=%.2f ", fromTop) + "blank=\(blankRows)/\(visibleRows)"
            + (alternateTopRow.map { " alt=\($0)" } ?? "") + String(format: " travel=%.1f slide=%.1f", travel, slide)
            + (liveOffset.map { " live=\($0)" } ?? "") + " sets=\(viewportSets)"
            + (flags.isEmpty ? "" : " " + flags)
    }
}

/// Watches `GhosttyScrollFrame`s as they come and records each way the picture went wrong for the user (the scroll
/// soak's oracles):
/// - `unsolicited`: the picture moved in the history while the user was idle (no finger, no fling, nothing else they
///   did for `settle` seconds), other than in a reflow the app documents;
/// - `gridDrift`: the same in the tall screen's live grid, where output moves it by design; reported, for judging;
/// - `settle`: a move in the history within `settle` after the user's scroll ended (a rest's snap); reported;
/// - `flicker`: with the user idle, the top line moved a line or more for at most `flickerFrames` frames, then came
///   back (to within a line, as output streams), against the way it went or by less than half;
/// - `bounce`: the same for the picture's position in rows (`fromTop`), a quarter row or more for at most
///   `bounceFrames` frames: the whole picture jumping and coming back, as the user's recording shows at rest;
/// - `dragJitter`: under one touch the top line moved against the way it had been moving, a line or more (the
///   driver's drags go one way at a time), as the cut-17 recording shows of the history under a slow drag;
/// - `blankFlash`: visible rows went blank for at most `flickerFrames` frames, then came back, the picture in place;
/// - `jumpToBottom`: from above the bottom to the bottom with the user idle;
/// - `jumpUp`: from the bottom or the live grid into the history with the user idle;
/// - `altMislaid`: a full-screen program's screen not at the picture's top for `mislaidFrames` frames or more, from
///   its first frame (no slide or travel on the alternate screen);
/// - `altEntry`: in the `entryFrames` frames before a full-screen program's first frame, the screen before moved by
///   its travel or slide with the user idle: dropped a frame early, they show the tall grid's top rows under it;
/// - `altExit`: the first frames after a full-screen program leaves aren't at the bottom, with the cursor's row in
///   view, within `exitFrames` frames.
/// All but `gridDrift` and `settle` fail a run (`isFailing`).
struct GhosttyScrollFrameOracle: Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case unsolicited, gridDrift, settle, flicker, bounce, dragJitter, blankFlash, jumpToBottom, jumpUp, altMislaid, altEntry, altExit

        var isFailing: Bool { ![.gridDrift, .settle].contains(self) }
    }

    struct Violation: Equatable, Sendable {
        var kind: Kind
        /// The frame it was found at, numbered from the oracle's first.
        var frame: Int
        var time: Double
        /// What happened, in a few words.
        var detail: String
        /// The frames around it, a `summary` each.
        var window: [String]
        /// The log tap's last event number then (`VoiceMuxLogTestTap`), so a report can list the events around it.
        var eventNumber: Int?
    }

    /// How long after the user's last action a move still counts as theirs.
    var settle: Double = 0.5
    /// How many frames a flicker or a blank flash can last.
    var flickerFrames = 3
    /// How many frames a bounce of the picture can last.
    var bounceFrames = 8
    /// The least move of the picture that is a bounce, in rows.
    var bounceRows = 0.25
    /// How many frames a mislaid alternate screen lasts before it is reported: two, so a frame caught between the
    /// entry and its first repaint is no failure.
    var mislaidFrames = 2
    /// How many frames before a full-screen program's first frame the screen before must keep its place.
    var entryFrames = 3
    /// How many frames after a full-screen program leaves the picture may take to reach the bottom.
    var exitFrames = 1
    /// How many frames before and after a violation its window keeps.
    var windowFrames = 6
    /// The most violations kept; the counts go on.
    var keepLimit = 60

    private(set) var frameCount = 0
    private(set) var counts: [Kind: Int] = [:]
    private(set) var violations: [Violation] = []
    /// Recent frames, the newest last, for the windows and the checks that look back.
    private var recent: [GhosttyScrollFrame] = []
    private var lastActiveTime = -Double.infinity
    /// Violations waiting for the frames after them to fill their windows.
    private var pending: [Violation] = []
    /// The last frame an excursion was reported at, by series, so one excursion is reported once.
    private var lastExcursionEnd: [Kind: Int] = [:]
    /// Frames in a row the alternate screen has been mislaid, and whether this run of them was reported.
    private var mislaidRun = 0
    private var mislaidReported = false
    /// Frames since a full-screen program left, while the picture hasn't reached the bottom; nil when none left.
    private var framesSinceExit: Int?
    /// Under the current touch: the way the top line last moved (+1 or -1), and the frame of the last jitter reported.
    private var dragDirection = 0
    private var lastJitter = -1_000_000
    private var wasAlternate = false

    var failureCount: Int { counts.filter { $0.key.isFailing }.map(\.value).reduce(0, +) }

    mutating func observe(_ frame: GhosttyScrollFrame, eventNumber: Int? = nil) {
        let index = frameCount
        frameCount += 1
        if frame.isUserActive || frame.reflowing { lastActiveTime = frame.time }
        if let previous = recent.last {
            checkMove(from: previous, to: frame, index: index, eventNumber: eventNumber)
        }
        recent.append(frame)
        checkExcursion(.flicker, .line, threshold: 1, tolerance: 1, frames: flickerFrames, index: index, eventNumber)
        checkExcursion(.bounce, .position, threshold: bounceRows, tolerance: 1, frames: bounceFrames, index: index, eventNumber)
        checkBlankFlash(index: index, eventNumber: eventNumber)
        checkDrag(index: index, eventNumber)
        checkAlternate(frame, index: index, eventNumber)
        let keep = max(windowFrames, bounceFrames + 2) + 1
        if recent.count > keep * 2 { recent.removeFirst(recent.count - keep * 2) }
        completeWindows(final: false)
    }

    /// Fills the windows of the violations still waiting for later frames with the frames there are.
    mutating func finish() {
        completeWindows(final: true)
    }

    /// The counts, then a block per kept violation: its kind, frame, time, detail, event number and window.
    var report: String {
        var lines = ["frames=\(frameCount) failures=\(failureCount) "
            + Kind.allCases.map { "\($0.rawValue)=\(counts[$0, default: 0])" }.joined(separator: " ")]
        for violation in violations + pending {
            lines.append(
                "! \(violation.kind.rawValue) frame=\(violation.frame) "
                    + String(format: "t=%.3f", violation.time) + " event=\(violation.eventNumber.map(String.init) ?? "-") "
                    + violation.detail
            )
            lines += violation.window.map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Checks

    private mutating func checkMove(
        from previous: GhosttyScrollFrame, to frame: GhosttyScrollFrame, index: Int, eventNumber: Int?
    ) {
        guard !frame.isUserActive, !frame.reflowing, !previous.reflowing else { return }
        if previous.region != .bottom, frame.region == .bottom {
            // A full-screen program starting shows its screen: no jump.
            guard frame.alternateTopRow == nil else { return }
            add(
                .jumpToBottom, index, frame, eventNumber,
                "from \(previous.region.rawValue) \(Self.place(previous)) to \(Self.place(frame))"
            )
            return
        }
        if previous.region != .history, frame.region == .history {
            add(.jumpUp, index, frame, eventNumber, "from \(previous.region.rawValue) \(Self.place(previous)) to \(Self.place(frame))")
            return
        }
        guard previous.region != .bottom, let moved = Self.move(from: previous, to: frame) else { return }
        let detail = "\(Self.place(previous)) to \(Self.place(frame)) (\(moved))"
        if frame.time - lastActiveTime < settle {
            if previous.region == .history { add(.settle, index, frame, eventNumber, detail) }
        } else {
            add(previous.region == .history ? .unsolicited : .gridDrift, index, frame, eventNumber, detail)
        }
    }

    /// A series' value on a frame: the top line, or the picture's position in rows.
    private enum Series {
        case line, position

        func value(_ frame: GhosttyScrollFrame) -> Double? {
            switch self {
            case .line: frame.topLine.map(Double.init)
            case .position: frame.fromTop
            }
        }
    }

    /// An excursion ending at the newest frame: from a frame before it, `series` went `threshold` or more away for at
    /// most `frames` frames (every one of them at least half that away) and came back to within `tolerance` of where
    /// it was, against the way it went or by less than half, with the user idle all along.
    private mutating func checkExcursion(
        _ kind: Kind, _ series: Series, threshold: Double, tolerance: Double, frames: Int,
        index: Int, _ eventNumber: Int?
    ) {
        guard let last = recent.last, let end = series.value(last), recent.count >= 3 else { return }
        let earlier = Array(recent.dropLast())
        for span in 1...frames where span < earlier.count {
            let start = earlier[earlier.count - span - 1]
            let between = earlier.suffix(span)
            let startIndex = index - span - 1
            guard startIndex > lastExcursionEnd[kind, default: -1], let from = series.value(start) else { continue }
            let window = [start] + between + [last]
            guard !window.contains(where: { $0.isUserActive || $0.reflowing }) else { return }
            let deviations = between.map { series.value($0).map { $0 - from } }
            guard deviations.allSatisfy({ $0 != nil }) else { continue }
            let values = deviations.compactMap { $0 }
            guard values.allSatisfy({ abs($0) >= threshold / 2 }),
                  let peak = values.max(by: { abs($0) < abs($1) }), abs(peak) >= threshold,
                  values.allSatisfy({ ($0 > 0) == (peak > 0) })
            else { continue }
            let back = end - from
            guard abs(back) <= tolerance, (back > 0) != (peak > 0) || back == 0 || abs(peak) >= abs(back) + threshold
            else { continue }
            lastExcursionEnd[kind] = index
            let unit = kind == .flicker ? "line(s)" : "row(s)"
            add(kind, index, last, eventNumber, String(
                format: "%@ %.2f %@ for %d frame(s), back to %+.2f",
                kind == .flicker ? "top line moved" : "picture moved", peak, unit, span, back
            ) + " (\(start.region.rawValue))")
            return
        }
    }

    /// Under a touch the top line goes one way: a move of a line or more against the way it went before, within the
    /// same touch, is jitter; reported at most once every `windowFrames` frames.
    private mutating func checkDrag(index: Int, _ eventNumber: Int?) {
        guard let last = recent.last, recent.count >= 2 else { return }
        let previous = recent[recent.count - 2]
        guard last.touching, previous.touching, !last.decelerating, let a = previous.topLine, let b = last.topLine
        else {
            dragDirection = 0
            return
        }
        guard b != a else { return }
        let direction = b > a ? 1 : -1
        defer { dragDirection = direction }
        guard dragDirection != 0, direction != dragDirection, index - lastJitter > windowFrames else { return }
        lastJitter = index
        add(.dragJitter, index, last, eventNumber, "top line \(a) to \(b) against the drag (\(last.region.rawValue))")
    }

    /// A full-screen program's screen kept off the picture's top: reported once per run of frames that long.
    private mutating func checkAlternate(_ frame: GhosttyScrollFrame, index: Int, _ eventNumber: Int?) {
        if frame.alternateTopRow == nil, wasAlternate { framesSinceExit = 0 }
        if frame.alternateTopRow != nil, !wasAlternate { checkAlternateEntry(index: index, eventNumber) }
        wasAlternate = frame.alternateTopRow != nil
        if let since = framesSinceExit {
            if frame.region == .bottom || frame.isUserActive {
                framesSinceExit = nil
            } else if since >= exitFrames {
                framesSinceExit = nil
                add(.altExit, index, frame, eventNumber, "not at the bottom \(since + 1) frame(s) after the program left: "
                    + "\(frame.region.rawValue) \(Self.place(frame))")
            } else {
                framesSinceExit = since + 1
            }
        }
        guard let row = frame.alternateTopRow, row != 0 else {
            mislaidRun = 0
            mislaidReported = false
            return
        }
        mislaidRun += 1
        guard mislaidRun >= mislaidFrames, !mislaidReported else { return }
        mislaidReported = true
        add(.altMislaid, index, frame, eventNumber, "the alternate screen's first row is \(row) rows below the top")
    }

    /// A full-screen program's first frame came: the frames just before it, still the screen before, kept its travel
    /// and slide, unless the user moved them.
    private mutating func checkAlternateEntry(index: Int, _ eventNumber: Int?) {
        let before = Array(recent.dropLast().suffix(entryFrames + 1))
        for (offset, pair) in zip(before, before.dropFirst()).enumerated() {
            let (previous, frame) = pair
            let moved = (frame.travel + frame.slide) - (previous.travel + previous.slide)
            guard !frame.isUserActive, frame.alternateTopRow == nil, abs(moved) >= 0.5 else { continue }
            add(.altEntry, index - before.count + 1 + offset, frame, eventNumber,
                String(format: "the screen before moved %.1f pt by its travel and slide before the program's first frame", moved))
            return
        }
    }

    /// Blank rows rose above the frames before and after, for at most `flickerFrames` frames, with the picture in
    /// place: the probe reads the terminal's text, so a blank line the picture moves past is no flash.
    private mutating func checkBlankFlash(index: Int, eventNumber: Int?) {
        guard let last = recent.last, recent.count >= 3 else { return }
        let earlier = recent.dropLast()
        for span in 1...flickerFrames where span < earlier.count {
            let before = earlier[earlier.endIndex - span - 1]
            let between = earlier.suffix(span)
            let base = max(before.blankRows, last.blankRows)
            guard let lowest = between.map(\.blankRows).min(), lowest > base,
                  before.visibleRows > 0, last.visibleRows > 0,
                  (between + [last]).allSatisfy({ abs($0.fromTop - before.fromTop) < 0.5 })
            else { continue }
            add(.blankFlash, index - 1, between.last ?? last, eventNumber,
                "blank \(before.blankRows) to \(lowest)+ and back to \(last.blankRows) in \(span) frame(s)"
                    + " (\(between.first?.region.rawValue ?? "?"))")
            return
        }
    }

    // MARK: Bookkeeping

    private mutating func add(_ kind: Kind, _ index: Int, _ frame: GhosttyScrollFrame, _ eventNumber: Int?, _ detail: String) {
        counts[kind, default: 0] += 1
        guard violations.count + pending.count < keepLimit else { return }
        // The frames before it, and it marked with `*`; a check that runs before the frame joins `recent` adds it.
        var window = recent.suffix(windowFrames + 1).map(\.summary)
        if recent.last != frame { window = Array(window.suffix(windowFrames)) + [frame.summary] }
        if !window.isEmpty { window[window.count - 1] = "* " + window[window.count - 1] }
        pending.append(Violation(
            kind: kind, frame: index, time: frame.time, detail: detail, window: window, eventNumber: eventNumber
        ))
    }

    /// Adds the frames after each pending violation to its window; one with `windowFrames` after it is done.
    private mutating func completeWindows(final: Bool) {
        guard !pending.isEmpty else { return }
        var waiting: [Violation] = []
        for var violation in pending {
            let after = frameCount - 1 - violation.frame
            if after >= windowFrames || final {
                let tail = recent.suffix(max(after, 0)).suffix(windowFrames)
                violation.window += tail.map { "> " + $0.summary }
                violations.append(violation)
            } else {
                waiting.append(violation)
            }
        }
        pending = waiting
    }

    /// How far the picture moved between two frames, in words, or nil when it stayed: by its top line when both have
    /// one, else by the rows from the top (half a row or more).
    static func move(from previous: GhosttyScrollFrame, to frame: GhosttyScrollFrame) -> String? {
        if let a = previous.topLine, let b = frame.topLine {
            return a == b ? nil : "\(b - a > 0 ? "+" : "")\(b - a) lines"
        }
        let rows = frame.fromTop - previous.fromTop
        return abs(rows) < 0.5 ? nil : String(format: "%+.1f rows", rows)
    }

    private static func place(_ frame: GhosttyScrollFrame) -> String {
        frame.topLine.map { "line \($0)" } ?? String(format: "row %.1f", frame.fromTop)
    }
}
#endif
