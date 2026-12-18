import CoreGraphics
import OSLog
import QuartzCore
import UIKit

struct GhosttyPaneScrollPosition: Equatable {
    let row: UInt64
    let cellOffset: Double

    func approximatelyEquals(_ other: GhosttyPaneScrollPosition?) -> Bool {
        guard let other else { return false }
        return row == other.row && abs(cellOffset - other.cellOffset) < 0.000_001
    }
}

enum GhosttyPaneScrollGeometry {
    /// The scroll state a drag's document is laid out from: the frame on screen's (`shownFrame`, the kit's
    /// `GhosttyFrameRows.scroll`) while that frame shows the bottom, so rows pushed into the history enter the
    /// document with the frame that shows them. From the live state they came a frame early when the state had them
    /// first, or a frame late when the renderer drew them before the state was read again, and either way the picture
    /// moved a row against the drag for a frame (soak #3/#4). So too as the drag crosses from the grid into the
    /// history: its viewport set is live at once, but the bottom's frame is still on screen, and a burst of lines that
    /// frame doesn't show moved the seam between them by the whole burst. Otherwise `live`: no frame's scroll, a frame
    /// of the history (whose rows keep their numbers), or a resize. Nor a frame with fewer rows than the state the
    /// document was last `laidOut` from: one drawn before it, such as a frame from before the history came in that a
    /// loaded phone shows only once a finger is down, would shrink the document under the finger to its one screen,
    /// and the scroll view, clamped to the top, would take the viewport to row 0.
    static func dragState(
        live: GhosttySurfaceScrollState, shownFrame: GhosttySurfaceScrollState?, laidOut: GhosttySurfaceScrollState? = nil
    ) -> GhosttySurfaceScrollState {
        guard let frame = shownFrame, frame.len == live.len, frame.offset >= frame.maxRow,
              frame.total >= laidOut?.total ?? 0
        else { return live }
        return frame
    }

    /// Where the surface's top goes in the document mid-drag: `layoutTop`, where the drag puts it (`surfaceOrigin`, for
    /// the row it asked Ghostty for), unless the frame on screen (`shownFrame`) was drawn a row or more from that row
    /// and, put where its rows belong, still covers the window (`windowTop` to `windowBottom`); then there. The renderer
    /// draws a row the drag asks for a frame or more later, and as the drag crosses from the tall grid into the history
    /// the frame before it, put where the new row's would go, moved the picture rows for a frame. Not for a frame of
    /// another size, or with more rows than the terminal has now: rows renumbered since it was drawn. Nor past the
    /// scroll view's end (`maxContentOffsetY`), the bounce, where the drag asks for no new row: the surface rides with
    /// the window there, and the frame's place, a row or more behind it, moved the picture a row and back.
    static func surfaceTop(
        layoutTop: CGFloat,
        shownFrame: GhosttySurfaceScrollState?,
        live: GhosttySurfaceScrollState,
        cellHeight: CGFloat,
        surfaceHeight: CGFloat,
        windowTop: CGFloat,
        windowBottom: CGFloat,
        maxContentOffsetY: CGFloat
    ) -> CGFloat {
        guard let frame = shownFrame, frame.len == live.len, frame.total <= live.total,
              cellHeight.isFinite, cellHeight > 0, layoutTop.isFinite
        else { return layoutTop }
        let tolerance = cellHeight / 100
        guard windowTop <= max(maxContentOffsetY, 0) + tolerance else { return layoutTop }
        let drawn = position(for: frame)
        let frameTop = (CGFloat(drawn.row) + CGFloat(drawn.cellOffset)) * cellHeight
        guard abs(frameTop - layoutTop) >= cellHeight - tolerance,
              frameTop <= windowTop + tolerance, frameTop + surfaceHeight >= windowBottom - tolerance
        else { return layoutTop }
        return frameTop
    }

    static func position(for state: GhosttySurfaceScrollState) -> GhosttyPaneScrollPosition {
        let row = min(state.offset, state.maxRow)
        let cellOffset = row == state.maxRow
            ? 0
            : min(max(state.cellOffset, 0), 0.999_999_999)
        return GhosttyPaneScrollPosition(row: row, cellOffset: cellOffset)
    }

    /// Whether a full-screen program's screen is on screen, so the pane is shown from its top: tmux or Ghostty's route
    /// says the pane is on its alternate screen, and the frame on screen was drawn there. The route changes a frame
    /// before the renderer draws the new screen, and the tall grid's frame keeps its travel and slide until then. The
    /// alternate screen keeps no history, so a frame drawn on it has a scroll total of its rows. A frame with no
    /// scroll state (an older kit), or no frame yet, goes by the route.
    static func showsAlternateScreen(isOnAlternateScreen: Bool, frame: GhosttyFrameRows?) -> Bool {
        guard isOnAlternateScreen else { return false }
        guard let scroll = frame?.scroll else { return true }
        return scroll.total == scroll.len && scroll.offset == 0
    }

    static func displayViewportSize(for bounds: CGRect) -> CGSize? {
        guard bounds.width.isFinite, bounds.height.isFinite else { return nil }
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        return CGSize(width: bounds.width, height: bounds.height)
    }

    /// The scroll view's content height: the history's rows, then the surface's. With the tall screen
    /// (`gridTravel` given) the surface is taller than `viewportHeight`, the scroll view's window, and its part is
    /// the window and the `gridTravel` its used rows travel up through (`gridTravel(rows:...)`); nil is a surface
    /// the window shows whole, today's.
    static func documentHeight(
        viewportHeight: CGFloat,
        cellHeight: CGFloat,
        state: GhosttySurfaceScrollState,
        gridTravel: CGFloat? = nil
    ) -> CGFloat {
        guard viewportHeight.isFinite, viewportHeight > 0 else { return 1 }
        guard cellHeight.isFinite, cellHeight > 0 else { return viewportHeight }

        if let gridTravel {
            let travel = gridTravel.isFinite ? max(gridTravel, 0) : 0
            return max(viewportHeight, CGFloat(state.maxRow) * cellHeight + viewportHeight + travel)
        }
        let gridHeight = CGFloat(state.total) * cellHeight
        let viewportGridHeight = CGFloat(state.len) * cellHeight
        let padding = max(0, viewportHeight - viewportGridHeight)
        return max(viewportHeight, gridHeight + padding)
    }

    /// The offset that shows `state`. At Ghostty's bottom row that is the followed bottom, the scroll view's end,
    /// or, for a rest in the grid region (`gridRest`, points below the grid's top row), that rest; above it, the
    /// row in the history, which ends at the grid's top row (`maxContentOffsetY` less `gridTravel`), or with the
    /// viewport pinned ahead of a rest, `pinLift` points below that row.
    static func contentOffsetY(
        for state: GhosttySurfaceScrollState,
        cellHeight: CGFloat,
        maxContentOffsetY: CGFloat,
        gridTravel: CGFloat = 0,
        gridRest: CGFloat? = nil,
        pinLift: CGFloat? = nil
    ) -> CGFloat {
        guard cellHeight.isFinite, cellHeight > 0 else { return 0 }

        let maxOffset = max(maxContentOffsetY, 0)
        let travel = Self.travel(gridTravel, maxContentOffsetY: maxOffset)
        let row = min(state.offset, state.maxRow)
        // Pinned ahead of a rest (`GhosttyPaneGridScroll.pin`): the window's top is the lift below the viewport's
        // top row, which may be in the grid's region.
        if let pinLift, pinLift.isFinite, row < state.maxRow {
            return min(max(CGFloat(row) * cellHeight + max(pinLift, 0), 0), maxOffset)
        }
        if row == state.maxRow {
            guard travel > 0, let gridRest, gridRest.isFinite else { return maxOffset }
            return min(maxOffset - travel + max(gridRest, 0), maxOffset)
        }
        let cellOffset = row == state.maxRow
            ? 0
            : min(max(state.cellOffset, 0), 0.999_999_999)
        let rawOffset = (CGFloat(row) + CGFloat(cellOffset)) * cellHeight
        return min(max(rawOffset, 0), maxOffset - travel)
    }

    /// `gridTravel` as the scroll view can have it: never negative, never past its end.
    private static func travel(_ gridTravel: CGFloat, maxContentOffsetY: CGFloat) -> CGFloat {
        guard gridTravel.isFinite else { return 0 }
        return min(max(gridTravel, 0), max(maxContentOffsetY, 0))
    }

    // MARK: The tall grid

    /// The part of a pane the scroll view shows, its window: all of it, or, for a pane that runs past the screen's
    /// bottom edge by more than half a row (the tall screen's, `TmuxClientSizePolicy`), the part above that edge.
    /// `screenBottom` is the edge in points down from the pane's top. A pane that ends at the edge, give or take a
    /// float's error, keeps its own height, so today's size scrolls as it did.
    static func scrollWindowHeight(paneHeight: CGFloat, screenBottom: CGFloat, cellHeight: CGFloat) -> CGFloat {
        guard paneHeight.isFinite, screenBottom.isFinite, cellHeight.isFinite, cellHeight > 0,
              screenBottom >= cellHeight, paneHeight - screenBottom > cellHeight / 2
        else { return paneHeight }
        return screenBottom
    }

    /// How far a surface taller than its window travels up within the document so its used rows (`rows`: the
    /// frame's content and its cursor, in points from the surface's top) end above `followTarget`, the toolbar's top
    /// in the window: whole rows, never so many that the surface's last row ends above the window's. 0 with nothing
    /// drawn, and for a surface no taller than its window.
    static func gridTravel(
        rows: GhosttyFrameRows?,
        followTarget: CGFloat,
        windowHeight: CGFloat,
        surfaceHeight: CGFloat,
        cellHeight: CGFloat
    ) -> CGFloat {
        guard cellHeight.isFinite, cellHeight > 0, windowHeight.isFinite, surfaceHeight.isFinite,
              let used = [rows?.contentBottom, rows?.cursorBottom].compactMap({ $0 }).filter(\.isFinite).max()
        else { return 0 }
        let room = ((surfaceHeight - windowHeight) / cellHeight + slideRowTolerance).rounded(.down)
        guard room > 0 else { return 0 }
        let target = followTarget.isFinite && followTarget > 0 ? min(followTarget, windowHeight) : windowHeight
        let needed = ((used - target) / cellHeight - slideRowTolerance).rounded(.up)
        return min(max(needed, 0), room) * cellHeight
    }

    /// The surface's rows a frame uses, its content's and its cursor's, from the grid's top, in whole rows (a float's
    /// error is no row); nil with nothing drawn. Rows past `GhosttyPaneGridScroll.travelRows` are the window's.
    static func usedRows(_ rows: GhosttyFrameRows?, cellHeight: CGFloat) -> UInt64? {
        guard cellHeight.isFinite, cellHeight > 0,
              let used = [rows?.contentBottom, rows?.cursorBottom].compactMap({ $0 }).filter(\.isFinite).max()
        else { return nil }
        return UInt64(max(0, (used / cellHeight - slideRowTolerance).rounded(.up)))
    }

    /// Where the surface's top sits in the document at `contentOffsetY`: on the window's top in the history, and at
    /// the grid's top row (`maxContentOffsetY` less `gridTravel`) in the grid region, where the offset moves the
    /// surface up instead of Ghostty's viewport. The two meet at the grid's top row, Ghostty's viewport at its
    /// bottom, so a row of history scrolled in moves the picture a row, as a row of travel does. The slide's lift
    /// (`surfaceLift`) comes off this.
    static func surfaceOrigin(
        forContentOffsetY contentOffsetY: CGFloat,
        maxContentOffsetY: CGFloat,
        gridTravel: CGFloat
    ) -> CGFloat {
        guard contentOffsetY.isFinite, maxContentOffsetY.isFinite else { return contentOffsetY }
        let maxOffset = max(maxContentOffsetY, 0)
        let travel = Self.travel(gridTravel, maxContentOffsetY: maxOffset)
        return contentOffsetY - min(max(contentOffsetY - (maxOffset - travel), 0), travel)
    }

    /// `rows` as the window shows them with the surface moved up `gridTranslate` points: for the slide, which works
    /// in the window.
    static func rowsInWindow(_ rows: GhosttyFrameRows, gridTranslate: CGFloat) -> GhosttyFrameRows {
        guard gridTranslate.isFinite, gridTranslate != 0 else { return rows }
        return GhosttyFrameRows(
            cursorTop: rows.cursorTop.map { $0 - gridTranslate },
            cursorBottom: rows.cursorBottom.map { $0 - gridTranslate },
            contentBottom: rows.contentBottom.map { $0 - gridTranslate }
        )
    }

    /// Where a scroll comes to rest: on the whole row nearest the one it was heading for, so with the grid's shift
    /// (`TerminalTopOverscan.gridShift`) a row boundary meets the screen's bottom edge and no row is cut there.
    /// Within half a row of the bottom it rests at the bottom, which needn't be a whole number of rows down.
    ///
    /// `slide` is the room below the bottom that a slid pane scrolls through (`GhosttyPaneSlide`), the rows the slide
    /// lifted off the pane's top. A scroll that ends in it, or within half a row above it, rests on whole rows up from
    /// its end (the slide's top): within half a row of that end with the whole slide, else part way down it, a place
    /// the pane keeps (`GhosttyPaneGridScroll.slideRestRows`) with the scroll to bottom button shown, however small.
    static func restingContentOffsetY(
        target: CGFloat,
        cellHeight: CGFloat,
        maxContentOffsetY: CGFloat,
        slide: CGFloat = 0
    ) -> CGFloat {
        let maxOffset = max(maxContentOffsetY, 0)
        guard cellHeight.isFinite, cellHeight > 0, target.isFinite else { return target }
        let slideTop = maxOffset + (slide.isFinite ? max(slide, 0) : 0)
        let clamped = min(max(target, 0), slideTop)
        if slideTop > maxOffset, clamped >= maxOffset - cellHeight / 2 {
            return max(slideTop - ((slideTop - clamped) / cellHeight).rounded() * cellHeight, maxOffset)
        }
        if isAtBottom(contentOffsetY: clamped, cellHeight: cellHeight, maxContentOffsetY: maxOffset) {
            return maxOffset
        }
        return min((clamped / cellHeight).rounded() * cellHeight, maxOffset)
    }

    /// Whether `contentOffsetY` shows the pane's bottom row: it is at or past half a row above the scroll view's end
    /// (`maxContentOffsetY`). A scroll resting there goes to the end (`restingContentOffsetY`), and the surface is
    /// put on its bottom row (`position(forContentOffsetY:)`), so the two never disagree. The end itself is often a
    /// little short of the bottom row's offset, as the document's height is a sum of fractional points, and a
    /// scroll the user lets go of rests on a device pixel; half a row covers both, and keeps the slide's room
    /// past the end, which only a pane at its bottom row lifts into, a whole bottom.
    static func isAtBottom(contentOffsetY: CGFloat, cellHeight: CGFloat, maxContentOffsetY: CGFloat) -> Bool {
        let maxOffset = max(maxContentOffsetY, 0)
        guard maxOffset > 0 else { return false }
        return contentOffsetY >= maxOffset - cellHeight / 2
    }

    /// `rows` as a count of whole rows when it is one but for a float's error (`slideRowTolerance` of a row), so a
    /// floor of it doesn't land a row short: a row's height in points is rarely an exact float.
    static func wholeRowsIfNearlyWhole(_ rows: CGFloat) -> CGFloat {
        let nearest = rows.rounded()
        return abs(rows - nearest) <= slideRowTolerance ? nearest : rows
    }

    /// How far a pane's surface slides up so the cursor and what is drawn below it stay above `cover`, the part of
    /// the pane's `visibleHeight` covered at its foot (the keyboard, the composer, the agent's bar): enough whole
    /// rows that the lower of `cursorBottom` and `contentBottom` and one row under it end above the cover. Never
    /// negative and never more than the cover rounded up to whole rows: enough to lift the pane's last row clear of
    /// the cover, which is all a cursor on that row needs since no row of the pane is under it. The part of a row
    /// past the cover lifts a bottom pane's rows drawn under the chrome (`TerminalBottomOverscan`); a pane whose
    /// bottom edge lies inside the cover (the top pane of a split) shows a strip of its background, shorter than a
    /// row, between its last row and the cover. All in points down from the pane's top edge; nil means no cursor
    /// shown, or nothing drawn. Whole rows keep the grid's shift (`TerminalTopOverscan.gridShift`).
    static func slide(
        contentBottom: CGFloat?,
        cursorBottom: CGFloat?,
        cover: CGFloat,
        visibleHeight: CGFloat,
        cellHeight: CGFloat
    ) -> CGFloat {
        guard cellHeight.isFinite, cellHeight > 0, cover.isFinite, cover > 0, visibleHeight.isFinite else { return 0 }
        guard let bottom = [contentBottom, cursorBottom].compactMap({ $0 }).filter(\.isFinite).max() else { return 0 }
        let needed = bottom + cellHeight - (visibleHeight - cover)
        let rows = (needed / cellHeight - slideRowTolerance).rounded(.up)
        return max(0, min(rows, coverRows(cover, cellHeight: cellHeight))) * cellHeight
    }

    /// How far a slid surface sits above the scroll view's visible top at `contentOffsetY`. The slide is room past
    /// the content's bottom (`maxContentOffsetY`): there the surface stays on the bottom rows and rises with the
    /// offset, so the slid rows scroll like any others; above it, in the history, it doesn't.
    static func surfaceLift(contentOffsetY: CGFloat, maxContentOffsetY: CGFloat, slide: CGFloat) -> CGFloat {
        guard contentOffsetY.isFinite, maxContentOffsetY.isFinite, slide.isFinite else { return 0 }
        return min(max(contentOffsetY - max(maxContentOffsetY, 0), 0), max(slide, 0))
    }

    /// Where the surface shows in its pane: the pane's visible size, raised by the slide's `lift`.
    static func surfaceFrameInPane(viewportSize: CGSize, lift: CGFloat) -> CGRect {
        CGRect(origin: CGPoint(x: 0, y: lift.isFinite ? -max(lift, 0) : 0), size: viewportSize)
    }

    /// The cover in whole rows, rounded up.
    static func coverRows(_ cover: CGFloat, cellHeight: CGFloat) -> CGFloat {
        (cover / cellHeight - slideRowTolerance).rounded(.up)
    }

    /// A row's height in points is a whole number of pixels, rarely an exact float: this much of a row is noise.
    static let slideRowTolerance: CGFloat = 0.001

    /// The part of a pane the cover hides, for its slide: a pane at `paneFrame` in a viewport whose terminal runs
    /// from `terminalTop` to `terminalBottom` (the top of the agent's bar's place, or of the toolbar row), with
    /// `cover` points over the terminal above its bottom edge. The pane's visible height runs from its top edge to
    /// the terminal's bottom edge, or its own if that is higher; a bottom pane's rows drawn under the chrome
    /// (`TerminalBottomOverscan`) don't count, so with nothing up nothing slides. A pane that ends above the cover
    /// isn't covered at all. `hiddenTop` is how much of a top pane's rows lie above the terminal's top edge, under
    /// the top bars (`TerminalTopOverscan`).
    static func paneCover(
        paneFrame: CGRect,
        terminalTop: CGFloat,
        terminalBottom: CGFloat,
        cover: CGFloat
    ) -> (cover: CGFloat, visibleHeight: CGFloat, hiddenTop: CGFloat) {
        guard paneFrame.minY.isFinite, paneFrame.maxY.isFinite, terminalTop.isFinite, terminalBottom.isFinite,
              cover.isFinite
        else { return (0, 0, 0) }
        let visibleBottom = min(paneFrame.maxY, terminalBottom)
        let visibleHeight = max(0, visibleBottom - paneFrame.minY)
        let covered = visibleBottom - (terminalBottom - max(cover, 0))
        let hiddenTop = min(max(terminalTop - paneFrame.minY, 0), visibleHeight)
        return (min(max(covered, 0), visibleHeight), visibleHeight, hiddenTop)
    }

    /// Ghostty's viewport position for `contentOffsetY`. The grid region, from the grid's top row
    /// (`maxContentOffsetY` less `gridTravel`) down, is its bottom row: there the surface moves instead.
    static func position(
        forContentOffsetY contentOffsetY: CGFloat,
        cellHeight: CGFloat,
        state: GhosttySurfaceScrollState,
        maxContentOffsetY: CGFloat,
        gridTravel: CGFloat = 0
    ) -> GhosttyPaneScrollPosition? {
        guard cellHeight.isFinite, cellHeight > 0 else { return nil }

        let clampedOffset = min(max(contentOffsetY, 0), max(maxContentOffsetY, 0))
        let maxRow = state.maxRow
        let travel = Self.travel(gridTravel, maxContentOffsetY: maxContentOffsetY)
        // The end of the scroll view, and the slide's room past it that clamps to the end, is the bottom row.
        let rows = wholeRowsIfNearlyWhole(clampedOffset / cellHeight)
        let rowDouble = rows.rounded(.down)
        guard rowDouble < CGFloat(maxRow),
              travel == 0 || clampedOffset < max(maxContentOffsetY, 0) - travel,
              !isAtBottom(contentOffsetY: clampedOffset, cellHeight: cellHeight, maxContentOffsetY: maxContentOffsetY)
        else {
            return GhosttyPaneScrollPosition(row: maxRow, cellOffset: 0)
        }

        let row = min(UInt64(max(rowDouble, 0)), maxRow)
        let fractional = Double(rows - rowDouble)
        return GhosttyPaneScrollPosition(
            row: row,
            cellOffset: min(max(fractional, 0), 0.999_999_999)
        )
    }
}

/// How a slide follows the keyboard's move (`GhosttyKeyboardAnimation`): for what is left of it, on its curve. Nil
/// once the move is over or too nearly over to animate.
struct GhosttySlideTiming: Equatable {
    var duration: TimeInterval
    var options: UIView.AnimationOptions

    /// Below this a move is as good as done; the slide is set at once.
    static let minimumDuration: TimeInterval = 1.0 / 120

    init?(keyboard: GhosttyKeyboardAnimation, now: TimeInterval) {
        guard keyboard.isRunning(at: now) else { return nil }
        let remaining = keyboard.beganAt + keyboard.duration - now
        guard remaining >= Self.minimumDuration else { return nil }
        duration = remaining
        // The keyboard's own curve (7) has no case of its own; its raw value in the curve's bits is how UIKit takes
        // it, which is how the keyboard's own animation runs.
        let curveBits = UInt(max(keyboard.curve, 0)) << 16
        // Not from the current state: the places are put back to where they were shown before it starts.
        options = [UIView.AnimationOptions(rawValue: curveBits), .allowUserInteraction]
    }
}

/// The tall grid's part of a pane's scroll (`GhosttyPaneScrollGeometry.gridTravel`): how far the surface travels
/// up at the followed bottom, and where the user's scroll rests in the grid region, in whole rows.
///
/// - At the bottom the travel never shrinks: a frame that draws less for a moment, as Ink's when it erases its
///   footer, leaves it. It grows with the used rows.
/// - A clear, an alternate screen or a resize (`reset`) follows the bottom again, and the next frame's rows set the
///   travel, smaller or not. So does the user's scroll coming to rest in the grid region (`rest`), from the frame on
///   screen; let go at the followed bottom, it only grows, as there a frame can be Ink's footer dip.
/// - Rows pushed into the history while the user rests in the grid move the rest up with the rows they read.
/// - Under a held redraw frame (`freeze`) the travel and the rest stay as they are, since they place the held
///   picture; a reset and rows pushed into the history wait for the hold's end (`thaw`). The user's scroll coming
///   to rest under it (`userRest`) moves only the rest, and drops neither.
/// - The user's scroll can also rest in the slide's room (`slideRestRows`), today's size or tall. It stays while
///   output comes, until the bottom is followed again (`follow`, the scroll to bottom button or input) or a reset.
/// - A rest output pushes up the grid (`wantsPin`) has Ghostty's viewport go up ahead of it (`pin`): a
///   frame Ghostty draws at its followed bottom starts at the grid's top, so once the place went past that row no
///   such frame showed it, and the window showed the grid's top for a frame or two until one drawn at the moved
///   viewport came (the soak's at-rest jumps of the rows past the top). Moved while the place is still in the grid,
///   frames drawn at the bottom show it from the rest until the first one drawn at the moved viewport
///   (`pinnedFrameShown`); from that one on the window's top is `pinLiftRows` below the viewport's top row, and
///   Ghostty keeps that row as output comes.
struct GhosttyPaneGridScroll: Equatable {
    /// Rows the surface travels up within the document at the followed bottom.
    private(set) var travelRows: UInt64 = 0
    /// Rows below the grid's top row where the user's scroll rests; nil follows the bottom.
    private(set) var restRows: UInt64?
    /// Whole rows up from the slid bottom (`GhosttyPaneSlide`) where the user's scroll rests in the slide's room,
    /// with Ghostty's viewport at its bottom and no rest in the grid; nil for none. The slide only lifts the surface,
    /// so this is no row of the terminal's and no kept place for a reconnect or a clear.
    private(set) var slideRestRows: UInt64?
    /// The next frame's rows set the travel, even a smaller one.
    private(set) var awaitsRows = false
    /// A held redraw frame covers the pane: frames and resets leave the travel and the rest until it ends.
    private(set) var isFrozen = false
    /// A reset that came under the held frame, applied at its end.
    private var pendingReset = false
    /// Rows pushed into the history under the held frame, which move a rest in the grid at its end.
    private var pendingHistoryRows: UInt64 = 0
    /// Rows pushed into the history past a rest at the grid's top row (`historyGrew`): the place went on up into the
    /// history by them, and Ghostty's viewport goes up by them (`takeRowsPastTop`).
    private(set) var rowsPastTop: UInt64 = 0
    /// Rows pushed into the history that Ghostty's state has and the frame on screen doesn't yet show
    /// (`historyGrewBeforeFrame`).
    private var historyRowsAwaitingFrame: UInt64 = 0
    /// Counts growths awaiting a frame, so a fallback knows its own.
    private var historyGeneration: UInt64 = 0
    /// A frame under the held one asked for a travel (`take`) or a slide (`refuseSlide`): at its end the frame on
    /// screen's is taken, as a pane gone quiet (a shell back from the alternate screen) sends no frame after it.
    private var refusedFrame = false
    /// Rows the window's top sits below Ghostty's viewport's top row, which went up ahead of a rest near the grid's
    /// top (`pin`); nil for none.
    private(set) var pinLiftRows: UInt64?
    /// The viewport went up ahead of the rest and no frame drawn there is on screen yet: frames drawn at the bottom
    /// show the place from the rest (`restRows`), which still moves with them.
    private(set) var pinAwaitsFrame = false

    /// A rest in the grid, with no pin yet: the viewport should go up ahead of it. Any rest, not only one near the
    /// grid's top: a burst of more rows than the rest in one frame took a place far below the top past it before a pin
    /// came, and the window showed the grid's top for a frame (seed 5's 72 rows over a rest of 48).
    var wantsPin: Bool {
        restRows != nil && pinLiftRows == nil && !isFrozen && !isPinHeld
    }

    /// The user's scroll is under way, from the drag's start to its rest (`holdPin`): no pin moves the viewport under
    /// it, as the scroll moves the viewport itself.
    private(set) var isPinHeld = false

    /// The user's drag begins: the place leaves its pin, and none comes until the scroll rests. True when it changed.
    @discardableResult
    mutating func holdPin() -> Bool {
        guard !isPinHeld else { return false }
        isPinHeld = true
        return true
    }

    /// The user's scroll came to rest: a rest in the grid may pin again. True when it changed.
    @discardableResult
    mutating func releasePin() -> Bool {
        guard isPinHeld else { return false }
        isPinHeld = false
        return true
    }

    /// Rows the scroll rests above the followed bottom while Ghostty's viewport is at its own bottom.
    var rowsAboveFollowedBottom: UInt64 {
        restRows.map { travelRows - min($0, travelRows) } ?? 0
    }

    /// The travel a frame at Ghostty's bottom asks for: it grows to it, or, after a reset or a rest, takes it. So does
    /// a frame whose rows (`usedRows`, `GhosttyPaneScrollGeometry.usedRows`) all end above the window's top while the
    /// bottom is followed: it would show nothing there, as after an erase no clear was counted for (bash's `clear`
    /// inside tmux, a home and an erase below). True when anything changed.
    @discardableResult
    mutating func take(targetRows: UInt64, usedRows: UInt64? = nil) -> Bool {
        guard !isFrozen else {
            refusedFrame = true
            return false
        }
        let previous = self
        let showsNothing = restRows == nil && slideRestRows == nil && usedRows.map { $0 <= travelRows } == true
        travelRows = awaitsRows || showsNothing ? targetRows : max(travelRows, targetRows)
        awaitsRows = false
        clampRest()
        return self != previous
    }

    /// The user's scroll came to rest `atRows` below the grid's top row, or nil at the followed bottom or in the
    /// history. The travel is the frame on screen's (`targetRows`), or, with no such frame (scrolled into the
    /// history, whose frames show history), the next frame's at the bottom. At the followed bottom the frame on
    /// screen only grows it, as `take` does, so a release during Ink's footer dip doesn't pull the bottom up; after a
    /// reset it takes it.
    @discardableResult
    mutating func rest(atRows: UInt64?, targetRows: UInt64?) -> Bool {
        historyRowsAwaitingFrame = 0
        let previous = self
        if let targetRows {
            travelRows = atRows == nil && !awaitsRows ? max(travelRows, targetRows) : targetRows
            awaitsRows = false
        } else {
            awaitsRows = true
        }
        restRows = atRows
        if atRows != nil { slideRestRows = nil }
        unpin()
        // A place set under a held frame (a clear's kept place put back) stands at its end.
        pendingReset = false
        pendingHistoryRows = 0
        clampRest()
        return self != previous
    }

    /// The user's scroll came to rest, as `rest` takes it. Under a held redraw frame the frame on screen is a
    /// reprint's middle, and a scroll doesn't end the hold: only the place is kept, while the travel stays and a reset
    /// or rows pushed into the history that came under the hold still apply at its end (`thaw`). So a clear under the
    /// hold drops a place the user picked in the grid: the hold's end follows the bottom.
    @discardableResult
    mutating func userRest(atRows: UInt64?, targetRows: UInt64?) -> Bool {
        guard isFrozen else { return rest(atRows: atRows, targetRows: targetRows) }
        historyRowsAwaitingFrame = 0
        let previous = self
        restRows = atRows
        if atRows != nil { slideRestRows = nil }
        unpin()
        clampRest()
        return self != previous
    }

    /// A reconnect's new terminal puts back a place counted with the old one's travel (`GhosttyKeptScrollAnchor`): it
    /// travels that far before the place goes back, so a rest in the grid region lands on the grid row it showed,
    /// rather than the travel's rows up into the history, or at the bottom of a pane with no history. Frames at the
    /// bottom then grow it as ever. Never shrinks the travel. True when it changed.
    @discardableResult
    mutating func carry(travelRows rows: UInt64) -> Bool {
        guard rows > travelRows else { return false }
        travelRows = rows
        return true
    }

    /// The user's scroll came to rest `rows` whole rows up from the slid bottom, in the slide's room, or nil for none
    /// there. True when it changed.
    @discardableResult
    mutating func restInSlide(rows: UInt64?) -> Bool {
        let rows = rows == 0 ? nil : rows
        guard rows != slideRestRows else { return false }
        slideRestRows = rows
        return true
    }

    /// Back to the followed bottom (the scroll to bottom button, input).
    @discardableResult
    mutating func follow() -> Bool {
        historyRowsAwaitingFrame = 0
        let unpinned = unpin()
        guard restRows != nil || slideRestRows != nil else { return unpinned }
        restRows = nil
        slideRestRows = nil
        pendingHistoryRows = 0
        return true
    }

    /// A clear, an alternate screen or a resize: the bottom is followed, and the next frame's rows set the travel.
    @discardableResult
    mutating func reset() -> Bool {
        historyRowsAwaitingFrame = 0
        let previous = self
        if isFrozen {
            pendingReset = true
            pendingHistoryRows = 0
        } else {
            restRows = nil
            slideRestRows = nil
            awaitsRows = true
            unpin()
        }
        return self != previous
    }

    /// Back at today's size (the tall screen off, or a factor of 1): nothing travels or rests. True when it changed.
    @discardableResult
    mutating func stopTraveling() -> Bool {
        historyRowsAwaitingFrame = 0
        let previous = self
        travelRows = 0
        restRows = nil
        slideRestRows = nil
        awaitsRows = false
        pendingReset = false
        pendingHistoryRows = 0
        unpin()
        return self != previous
    }

    /// A frame under the held one would move the pane's slide (`GhosttyPaneSlide`), which places the held picture as
    /// the travel does: at the hold's end the frame on screen's rows are taken, as for a travel refused (`take`).
    mutating func refuseSlide() {
        guard isFrozen else { return }
        refusedFrame = true
    }

    /// A held redraw frame now covers the pane (`GhosttyManagedSurface`'s redraw hold).
    mutating func freeze() {
        isFrozen = true
        let rows = historyRowsAwaitingFrame
        historyRowsAwaitingFrame = 0
        historyGrew(byRows: rows)
    }

    /// The held frame is gone: a reset that came under it applies, or else rows pushed into the history move a rest
    /// in the grid. True when the travel or the rest changed, so the pane moves, or when a frame under the hold asked
    /// for a travel, so the frame on screen's is taken now (`take`): the next frame may never come. A pane that never
    /// travels, as with the tall screen off, never asks, and a reset alone moves nothing.
    @discardableResult
    mutating func thaw() -> Bool {
        guard isFrozen else { return false }
        let previous = (travelRows, restRows, slideRestRows, pinLiftRows)
        let asked = refusedFrame
        refusedFrame = false
        isFrozen = false
        if pendingReset {
            restRows = nil
            slideRestRows = nil
            awaitsRows = true
            unpin()
        } else if pendingHistoryRows > 0 {
            historyGrew(byRows: pendingHistoryRows)
        }
        pendingReset = false
        pendingHistoryRows = 0
        return asked || previous != (travelRows, restRows, slideRestRows, pinLiftRows)
    }

    /// Rows went into the history from the grid's top, as read from Ghostty's state, which has them before its
    /// renderer draws them: a rest in the grid moves with the next frame (`frameShown`), which shows them moved, or
    /// when that frame doesn't come (`fallbackElapsed`). Under a held redraw frame they wait for its end, as
    /// `historyGrew`'s do. Returns the growth's generation, for its fallback.
    @discardableResult
    mutating func historyGrewBeforeFrame(byRows rows: UInt64) -> UInt64 {
        guard restRows != nil, rows > 0 else { return historyGeneration }
        if isFrozen {
            historyGrew(byRows: rows)
        } else {
            historyRowsAwaitingFrame += rows
            historyGeneration &+= 1
        }
        return historyGeneration
    }

    /// A frame of the renderer's is on screen: rows pushed into the history before it move a rest now, once. True
    /// when the rest moved.
    @discardableResult
    mutating func frameShown() -> Bool {
        guard historyRowsAwaitingFrame > 0 else { return false }
        let rows = historyRowsAwaitingFrame
        historyRowsAwaitingFrame = 0
        return historyGrew(byRows: rows)
    }

    /// No frame came for the growth of `generation`: its rows move a rest now. A later growth has its own fallback, so
    /// an older one's does nothing, rather than move a rest before the frame that shows the later rows.
    @discardableResult
    mutating func fallbackElapsed(generation: UInt64) -> Bool {
        guard generation == historyGeneration else { return false }
        return frameShown()
    }

    /// Rows went into the history from the grid's top while the user rests in the grid region: the rest goes up with
    /// what it showed. Rows past the grid's top row take the place on up into the history (`rowsPastTop`), so the
    /// lines on screen stay there and don't follow the output.
    @discardableResult
    mutating func historyGrew(byRows rows: UInt64) -> Bool {
        guard let rest = restRows, rows > 0 else { return false }
        guard !isFrozen else {
            if !pendingReset { pendingHistoryRows += rows }
            return false
        }
        if rows > rest {
            restRows = nil
            rowsPastTop += rows - rest
            // A burst past the rest before a frame at the moved viewport came: the place goes up into the
            // history as before the pin (`pinOverrun`).
            if pinAwaitsFrame {
                unpin()
                pinOverrun = true
            }
        } else {
            restRows = rest - rows
        }
        return true
    }

    /// A burst pushed the rest past the grid's top while the pin waited for its frame (`historyGrew`), once; for the
    /// pane's count of them.
    private(set) var pinOverrun = false

    mutating func takePinOverrun() -> Bool {
        defer { pinOverrun = false }
        return pinOverrun
    }

    /// The rows the place went up into the history past the grid's top (`rowsPastTop`), for Ghostty's viewport to
    /// go up by, once.
    mutating func takeRowsPastTop() -> UInt64 {
        defer { rowsPastTop = 0 }
        return rowsPastTop
    }

    /// Ghostty's viewport is going up ahead of the rest (`wantsPin`) to a row `liftRows` above the window's top. Not
    /// past the travel: a frame drawn there must still cover the window. True when it pinned.
    @discardableResult
    mutating func pin(liftRows: UInt64) -> Bool {
        guard restRows != nil, pinLiftRows == nil, !isFrozen, liftRows <= travelRows else { return false }
        pinLiftRows = liftRows
        pinAwaitsFrame = true
        return true
    }

    /// The first frame drawn at the viewport the pin moved is on screen: the window's top is the pin's lift below
    /// its top row from now on, and the rest in the grid is over. True when it changed.
    @discardableResult
    mutating func pinnedFrameShown() -> Bool {
        guard pinAwaitsFrame else { return false }
        pinAwaitsFrame = false
        restRows = nil
        historyRowsAwaitingFrame = 0
        return true
    }

    /// The place leaves the pin (the user's drag begins, which moves the viewport itself). True when it changed.
    @discardableResult
    mutating func unpin() -> Bool {
        guard pinLiftRows != nil else { return false }
        pinLiftRows = nil
        pinAwaitsFrame = false
        pinReturnRow = nil
        return true
    }

    /// The viewport row the pin's frames were drawn at, while Ghostty's viewport goes back to the place's own row
    /// (`beginPinReturn`): the pane stays laid out pinned until a frame drawn there is on screen.
    private(set) var pinReturnRow: UInt64?

    /// Where a shown pin puts the window's top, as a row of Ghostty's (`pinnedRow`, the viewport's top row the pin
    /// keeps, plus the lift): within the grid's region from `maxRow` on, else a row of the history.
    func pinPlaceRow(pinnedRow: UInt64) -> UInt64? {
        guard let lift = pinLiftRows, !pinAwaitsFrame else { return nil }
        return (pinReturnRow ?? pinnedRow) + lift
    }

    /// The place `placeRow` without the pin, for a history of `maxRow` rows: a rest in the grid with the viewport at
    /// its bottom, or the history row with no rest; the followed bottom past the travel.
    mutating func settlePin(placeRow: UInt64, maxRow: UInt64) {
        unpin()
        restRows = placeRow >= maxRow ? placeRow - maxRow : nil
        historyRowsAwaitingFrame = 0
        clampRest()
    }

    /// No output pushed rows into the history for a while: Ghostty's viewport goes back to the place's own row,
    /// from the pin's `pinnedRow`, so a pin never outlives the output it was for. True when it began.
    @discardableResult
    mutating func beginPinReturn(pinnedRow: UInt64) -> Bool {
        guard pinLiftRows != nil, !pinAwaitsFrame, pinReturnRow == nil, !isFrozen, !isPinHeld else { return false }
        pinReturnRow = pinnedRow
        return true
    }

    /// Ghostty's viewport didn't go back from the pin: the place stays pinned.
    mutating func cancelPinReturn() {
        pinReturnRow = nil
    }

    /// The first frame drawn away from the pinned row is on screen (`beginPinReturn`): the place is its own again.
    /// True when it changed.
    @discardableResult
    mutating func pinReturnShown(maxRow: UInt64) -> Bool {
        guard let row = pinReturnRow, let lift = pinLiftRows else { return false }
        settlePin(placeRow: row + lift, maxRow: maxRow)
        return true
    }

    /// Where a place `rowsAboveFollowedBottom` rows up, `cellOffset` into its row, goes in a history of `maxRow`
    /// rows: Ghostty's viewport row and part row, and the rest in the grid region below the grid's top row (nil for
    /// none). Within the travel it rests in the grid with the viewport at its bottom, on whole rows; past it, in the
    /// history, its part row kept; past that, at the followed bottom. A place no rows up keeps its part row, as
    /// before the tall grid.
    func place(
        rowsAboveFollowedBottom rows: UInt64,
        cellOffset: Double = 0,
        maxRow: UInt64
    ) -> (row: UInt64, cellOffset: Double, gridRestRows: UInt64?) {
        if rows == 0 { return (maxRow, cellOffset, nil) }
        if rows <= travelRows { return (maxRow, 0, travelRows - rows) }
        let historyRows = rows - travelRows
        guard historyRows <= maxRow else { return (maxRow, 0, nil) }
        return (maxRow - historyRows, cellOffset, nil)
    }

    /// A rest at or past the travel's end is the followed bottom.
    private mutating func clampRest() {
        if let rest = restRows, rest >= travelRows { restRows = nil }
        if restRows == nil, pinAwaitsFrame { unpin() }
    }
}

/// A pane's slide (`GhosttyPaneScrollGeometry.slide`) as frames come and go.
///
/// - It grows only while the cursor is in the rows the cover hides when nothing slides, so a screen that fills the
///   pane with its cursor parked higher up keeps its top rows. A program that hides the terminal's cursor and draws
///   its own shows none, so its lowest drawn row counts as the cursor's.
/// - It never lifts the cursor's row above the pane's visible top: a full-screen program whose cursor goes back up
///   (vim's `gg`) brings its top rows back, even though what it draws still reaches the bottom.
/// - It shrinks to what is needed when the cover does (the keyboard going down), and to nothing when the pane
///   clears: the cursor shown in its top two visible rows, or nothing drawn but the cursor. A frame that draws less
///   for a moment, as Ink's when it erases its footer or a taller region to draw it again, leaves it where it is,
///   even when the cursor rises above the cover for that frame. A clear is told by where the cursor is rather than
///   by how long the slide has looked unneeded, since a pane that goes quiet after its erase publishes no frame to
///   end such a wait.
struct GhosttyPaneSlide: Equatable {
    /// Points the surface sits above its place, whole rows.
    private(set) var offset: CGFloat = 0
    private var lastCover: CGFloat = 0

    /// Rows of the pane's top a cursor in which means the pane cleared.
    static let clearedRows: CGFloat = 2

    /// Takes the latest frame's `rows` (in points; nil when there is no frame that shows the pane's bottom, as
    /// while it is scrolled up) and the cover over the pane's foot. `hiddenTop` is the part of the pane's top under
    /// the top bars. True when the slide changed.
    @discardableResult
    mutating func update(
        rows: GhosttyFrameRows?,
        cover: CGFloat,
        visibleHeight: CGFloat,
        hiddenTop: CGFloat = 0,
        cellHeight: CGFloat
    ) -> Bool {
        let previous = offset
        let coverShrank = cover < lastCover
        offset = next(
            rows: rows, cover: cover, visibleHeight: visibleHeight, hiddenTop: hiddenTop, cellHeight: cellHeight,
            coverShrank: coverShrank
        )
        lastCover = cover
        return offset != previous
    }

    private func next(
        rows: GhosttyFrameRows?,
        cover: CGFloat,
        visibleHeight: CGFloat,
        hiddenTop: CGFloat,
        cellHeight: CGFloat,
        coverShrank: Bool
    ) -> CGFloat {
        guard cellHeight.isFinite, cellHeight > 0, cover.isFinite, cover > 0, visibleHeight.isFinite else { return 0 }
        let capped = min(offset, GhosttyPaneScrollGeometry.coverRows(cover, cellHeight: cellHeight) * cellHeight)
        guard let rows else { return capped }
        // A program that hides the terminal's cursor and draws its own publishes none: its lowest drawn row, where
        // such a program keeps its input, stands in for the cursor's.
        let ownCursor = rows.cursorBottom == nil ? rows.contentBottom : nil
        guard let cursorTop = rows.cursorTop ?? ownCursor.map({ $0 - cellHeight }),
              let cursorBottom = rows.cursorBottom ?? ownCursor,
              cursorTop.isFinite, cursorBottom.isFinite
        else { return capped }
        let target = GhosttyPaneScrollGeometry.slide(
            contentBottom: rows.contentBottom,
            cursorBottom: cursorBottom,
            cover: cover,
            visibleHeight: visibleHeight,
            cellHeight: cellHeight
        )
        let tolerance = GhosttyPaneScrollGeometry.slideRowTolerance
        let cursorRow = (cursorTop - max(hiddenTop, 0)) / cellHeight
        // The cursor's row stays at or below the pane's visible top.
        let cursorLimit = max(0, (cursorRow + tolerance).rounded(.down)) * cellHeight
        var slide = capped
        if target > capped,
           cursorBottom + cellHeight - (visibleHeight - cover) > cellHeight * tolerance {
            slide = target
        } else if target < capped {
            let cleared = rows.contentBottom == nil || cursorRow < Self.clearedRows - tolerance
            if cleared { slide = 0 } else if coverShrank { slide = target }
        }
        return min(slide, cursorLimit)
    }
}

@MainActor
final class GhosttyPaneScrollContainerView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    let scrollView = UIScrollView()
    private let contentView = UIView()
    private let rendererRecoveryImageView = UIImageView()
    /// The pane's last good frame, over its terminal while a full redraw settles. Drawn at its own size from the
    /// top left, so a frame from before a resize keeps its glyphs' size; a resize's, placed in it (`placeHeldPicture`).
    let redrawSettleImageView = UIImageView()
    let redrawSettlePictureLayer = CALayer()
    var heldPicture = GhosttyHeldPicture()

    /// The viewport borrows the one retained pane surface it currently shows.
    /// `TmuxTerminalSession` owns that surface independently of UIKit attachment.
    private var surface: GhosttyManagedSurface?
    /// A new frame of the surface is on screen, called once the pane has laid itself out for it.
    var onRendererFrame: (() -> Void)?
    /// For the kept terminal shown while reconnecting: the pane's view stays here until this container lets it go,
    /// and the screen's own viewport, still updating as it leaves, neither takes it back nor removes it.
    private(set) var claimsSurfaceView = false
    private(set) var displayScale: CGFloat = max(UIScreen.main.scale, 1)
    private var isApplyingProgrammaticUpdate = false
    private var lastAppliedScrollRoute: GhosttySurfaceScrollRoute?
    private var isUserViewportScrolling = false
    /// For Instruments: a drag and its deceleration, next to Ghostty's frame signposts.
    private static let signposter = OSSignposter(subsystem: "io.github.brock8503.voicemux", category: .pointsOfInterest)
    private var viewportScrollSignpost: OSSignpostIntervalState?
    var lastSentViewportScrollPosition: GhosttyPaneScrollPosition?

    /// The part of the pane the keyboard, the composer or the agent's bar covers at its foot, and the pane's visible
    /// height that it covers the bottom of (`GhosttyPaneScrollGeometry.paneCover`), set by the viewport.
    private(set) var coverHeight: CGFloat = 0
    private(set) var coverVisibleHeight: CGFloat = 0
    private var coverHiddenTop: CGFloat = 0
    /// When the screen's cover last changed, for the slide's log line.
    private var coverChangedAt: TimeInterval = 0
    /// How far the surface sits above its place to keep the cursor above the cover. At the bottom the scroll view
    /// rests that far past its content (a bottom inset of the same height), so scrolling up first brings the slid
    /// rows back down, and scrolled up into history the surface is where the user put it.
    private var slide = GhosttyPaneSlide()
    /// Set while `synchronizeSlide` lays the pane out at a slide it chose: the layout keeps that slide rather than
    /// taking the frame's again.
    private var isPlacingSlide = false
    /// With the tall screen (`TmuxClientSizePolicy`), the pane runs past the screen's bottom edge and the scroll view
    /// shows only the part above it, this high (`GhosttyPaneScrollGeometry.scrollWindowHeight`); nil when it shows
    /// the whole pane, as at today's size.
    private var tallWindowHeight: CGFloat?
    /// The renderer's layer, watched for each frame it publishes (its `contents`) to read the frame's rows
    /// (`GhosttyFrameRows`) in the same main-thread step that shows the frame.
    private weak var observedRendererLayer: CALayer?
#if DEBUG
    /// For the scroll soak's probe: the rows of the frame on screen and the viewport's offset they were read at
    /// (`scrollFrameForTesting`).
    private var publishedFrameRows = GhosttyPublishedFrameRows<PublishedRows>()
    /// Probe (`GhosttyScrollTrace`): watches every change of the scroll view's offset and content size.
    private var scrollTraceObservations: [NSKeyValueObservation] = []
#endif
    private var rendererFrameObservation: NSKeyValueObservation?
    private var lastFrameRowsData: Data?
    /// The scroll state the document was last laid out from mid-drag (`GhosttyPaneScrollGeometry.dragState`).
    private var dragDocumentState: GhosttySurfaceScrollState?
    /// The scroll state the document was last laid out from, mid-drag or not: a drag's document doesn't go back to a
    /// frame drawn before it (`GhosttyPaneScrollGeometry.dragState`).
    var laidOutDocumentState: GhosttySurfaceScrollState?
    /// The reasons already logged, each once a launch, and whether any frame's rows have decoded yet: before the
    /// first does, a layer without them is a renderer that hasn't published yet, not a failure.
    private static var loggedFrameRowsFailures: Set<String> = []
    private static var hasDecodedFrameRows = false
    private var submitRouteForwardedMouseScroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?
    private var submitRouteForwardedMousePosition: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?

    /// UIKit-native scroll physics for the forwarded scroll routes:
    /// pan and deceleration of this hidden scroll view produce the
    /// offset deltas forwarded as precise scroll events, so flicks
    /// coast on Apple's deceleration curve exactly like a trackpad.
    /// On the mouse-report route the events become wheel reports; on
    /// the alt-screen-cursor route the engine converts them to cursor
    /// keys (the same wheel-with-inertia semantics desktop terminals
    /// give alternate-scroll apps). The route is revalidated on every
    /// delta, so leftover momentum never becomes input for whatever
    /// mode comes next.
    private let physicsScrollView = GhosttyScrollPhysicsView()
    private var physicsForwardingGesture = GhosttyRouteForwardingScrollGesture(
        preciseScale: GhosttyScrollTuning.routeForwardedGain
    )
    private var physicsDeltaBudget = GhosttyScrollDeltaBudget(unitsPerSecond: 0)
    private var physicsTailCutoff = GhosttyScrollTailCutoff()
    private var physicsVelocityGain = GhosttyScrollVelocityGain()
    private var physicsPeakMultiplier: Double = 1
    private var physicsReportedOffsetY: CGFloat?
    private var isPhysicsGestureActive = false
    private var isRecenteringPhysicsScroll = false

    /// Set when a touch catches a live deceleration. The tap from that touch is
    /// the catch, not a click, as in native scroll views; the composite
    /// viewport's tap handler consumes it before forwarding mouse actions.
    private var lastMomentumCatchAt: TimeInterval?
    private static let momentumCatchTapWindow: TimeInterval = 0.4
    /// When a scroll of either kind last came to rest: a touch that catches a fling can end it before the touch
    /// reaches the pane's other gestures.
    private var lastScrollStoppedAt: TimeInterval?

    /// Per-route caps on reports per second of one gesture. Each mouse-report
    /// tick makes the remote TUI repaint, and each remote-history tick makes the
    /// server send a new frame, so those caps stay low. An alt-screen-cursor tick
    /// is one cursor key moving one line, so fast flicks need a higher cap.
    private static let maxMouseReportTicksPerSecond: Double = 60
    private static let maxAltScreenTicksPerSecond: Double = 150



    convenience init(claiming claimsSurfaceView: Bool) {
        self.init(frame: .zero)
        self.claimsSurfaceView = claimsSurfaceView
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    func update(
        surface: GhosttyManagedSurface,
        displayScale: CGFloat,
        submitRouteForwardedMouseScroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?,
        submitRouteForwardedMousePosition: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?
    ) -> Bool {
        guard mayShow(surface, retry: retrying(
            surface, displayScale, submitRouteForwardedMouseScroll, submitRouteForwardedMousePosition
        )) else { return false }
        let normalizedDisplayScale = max(displayScale, 1)
        let didChangeScale = self.displayScale != normalizedDisplayScale
        self.displayScale = normalizedDisplayScale
        self.submitRouteForwardedMouseScroll = submitRouteForwardedMouseScroll
        self.submitRouteForwardedMousePosition = submitRouteForwardedMousePosition

        var needsLayout = didChangeScale
        // Another viewport that showed this surface may have taken its view away (as when a reconnect hands the
        // old terminal from the screen to the kept terminal over it); attach it again.
        if self.surface !== surface || surface.view.superview !== contentView {
            GhosttyRuntimeTrace.diagnostics(
                "scroll.update attach old=\(ghosttyDiagnosticShortID(self.surface?.id)) new=\(ghosttyDiagnosticShortID(surface.id)) bounds=\(ghosttyDiagnosticRect(bounds)) surface={\(surface.diagnosticSummary())}"
            )
            haltPhysicsScroll()
            self.surface.map { leave($0, for: surface) }
            resetViewportScrollInteractionState()
            self.surface = surface
            laidOutDocumentState = nil
            slide = GhosttyPaneSlide()

            if surface.view.superview !== contentView {
                surface.view.removeFromSuperview()
                contentView.addSubview(surface.view)
            }

            bindCallbacks(of: surface)
            needsLayout = true
        }
        surface.view.isHidden = false
        surface.view.alpha = 1
        surface.view.layer.opacity = 1
        observeRendererFrames()
        synchronizeRendererRecovery()
        synchronizeRedrawSettle()

        needsLayout = synchronizeRoute() || needsLayout
        if needsLayout {
            setNeedsLayout()
        }
        return needsLayout
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The pane's frames are cell geometry and never animate, even in a layout pass that
        // runs inside another animation.
        UIView.performWithoutAnimation {
            // Resizing the scroll view can move its offset, as when a new container takes its first size.
            // That isn't the user scrolling, so the surface keeps its position (and its anchor to the bottom)
            // and the sync below shows it.
            let windowHeight = measuredScrollWindowHeight()
            tallWindowHeight = windowHeight < bounds.height ? windowHeight : nil
            withProgrammaticScrollSynchronization {
                scrollView.frame = tallWindowHeight.map {
                    CGRect(origin: bounds.origin, size: CGSize(width: bounds.width, height: $0))
                } ?? bounds
            }
            physicsScrollView.frame = bounds
            rendererRecoveryImageView.frame = bounds
            redrawSettleImageView.frame = bounds
            physicsScrollView.synchronizeVirtualContent()
            recenterPhysicsScrollIfIdle()
            observeRendererFrames()
            synchronizeFromSurface()
        }
    }

    /// The viewport's cover over this pane (`GhosttyPaneScrollGeometry.paneCover`). A change slides the surface at
    /// once, in the same layout pass, from the rows of the frame already on screen.
    func updateCover(height: CGFloat, visibleHeight: CGFloat, hiddenTop: CGFloat, changedAt: TimeInterval) {
        coverChangedAt = changedAt
        // The pane moved against the screen's bottom edge without changing its size: its window follows.
        let windowHeight = measuredScrollWindowHeight()
        if (windowHeight < bounds.height ? windowHeight : nil) != tallWindowHeight { setNeedsLayout() }
        guard height != coverHeight || visibleHeight != coverVisibleHeight || hiddenTop != coverHiddenTop
        else { return }
        coverHeight = height
        coverVisibleHeight = visibleHeight
        coverHiddenTop = hiddenTop
        guard !isActiveViewportScrollInteraction else { return }
        let previousSlide = slide
        let traveled = updateGridTravel()
        guard updateSlide() || traveled else { return placeResizedHeldPictureForCover() }
        synchronizeSlide(from: previousSlide)
    }

    /// The surface the container shows, if any.
    var attachedSurface: GhosttyManagedSurface? { surface }

    /// The surface's calls to this view, for the surface it shows only (`releaseCallbacks(of:)` undoes them).
    private func bindCallbacks(of surface: GhosttyManagedSurface) {
        surface.onScrollStateChange = { [weak self, weak surface] in
            guard let self, self.surface === surface else { return }
            self.synchronizeFromSurface()
        }
        surface.onScrollToBottom = { [weak self, weak surface] in
            guard let self, self.surface === surface else { return }
            self.stopViewportScroll()
        }
        surface.readFingerState = { [weak self, weak surface] in
            guard let self, self.surface === surface else { return .lifted }
            return self.fingerState
        }
        surface.onRendererRecoveryChange = { [weak self, weak surface] in
            guard let self, self.surface === surface else { return }
            self.synchronizeRendererRecovery()
        }
        surface.onRedrawSettleChange = { [weak self, weak surface] in
            guard let self, self.surface === surface else { return }
            self.synchronizeRedrawSettle()
        }
    }

    /// The user's finger on the pane's scroll: down, moving or still, or lifted with the scroll still coasting.
    private var fingerState: GhosttyFingerState {
        GhosttyFingerState(
            touching: isUserViewportScrolling || scrollView.isTracking || scrollView.isDragging || isPhysicsGestureActive
                || physicsScrollView.isTracking || physicsScrollView.isDragging,
            coasting: scrollView.isDecelerating || physicsScrollView.isDecelerating
        )
    }

#if DEBUG
    /// Probe (`GhosttyScrollTrace`): the scroll view's offset `y`, content height `h`, bounds height `b` and scroll
    /// window `w` in points, the cell height `ch`, the offset and height in rows (`r`, `hr`), and whether the scroll
    /// view is tracking, dragging or decelerating (`t`, `d`, `c`) and the change is one of ours (`p`).
    var scrollTraceGeometry: String {
        let cell = surface.map(cellHeight(for:)) ?? 0
        let offsetY = scrollView.contentOffset.y
        let height = scrollView.contentSize.height
        func text(_ value: CGFloat) -> String { GhosttyScrollTrace.text(value) }
        func flag(_ value: Bool) -> Int { value ? 1 : 0 }
        return "y=\(text(offsetY)) h=\(text(height)) b=\(text(scrollView.bounds.height))"
            + " w=\(text(scrollWindowHeight)) ch=\(text(cell))"
            + " r=\(text(cell > 0 ? offsetY / cell : -1)) hr=\(text(cell > 0 ? height / cell : -1))"
            + " t=\(flag(scrollView.isTracking)) d=\(flag(scrollView.isDragging))"
            + " c=\(flag(scrollView.isDecelerating)) p=\(flag(isApplyingProgrammaticUpdate))"
    }

    /// Probe: observations that note every change of the offset (`off`) and the content height (`csz`), whoever
    /// made it, the scroll view's own pull of an offset into a shorter document included.
    private func makeScrollTraceObservations() -> [NSKeyValueObservation] {
        guard GhosttyScrollTrace.isEnabled else { return [] }
        let owner = GhosttyPaneFrameObserverReference(self)
        let offset = scrollView.observe(\.contentOffset, options: [.old]) { _, change in
            let old = change.oldValue?.y ?? -1
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { owner.container?.noteScrollTraceChange("off", from: old) }
        }
        let size = scrollView.observe(\.contentSize, options: [.old]) { _, change in
            let old = change.oldValue?.height ?? -1
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { owner.container?.noteScrollTraceChange("csz", from: old) }
        }
        return [offset, size]
    }

    private func noteScrollTraceChange(_ tag: String, from old: CGFloat) {
        let new = tag == "off" ? scrollView.contentOffset.y : scrollView.contentSize.height
        guard old != new else { return }
        GhosttyScrollTrace.note(tag, "from=\(GhosttyScrollTrace.text(old)) \(scrollTraceGeometry)")
    }

    /// For UI tests (`terminal.pane.rows`): the scroll state as `offset/maxRow/len`, whether a frame is held
    /// over the pane (`held=1`), how many times the surface set its viewport (`sets=`) and how many of those with no
    /// frame held (`unheld=`), how many of the viewport's rows have anything on them (`filled=`), then its top three
    /// rows, a line each. One read gives all of them, so a test sampling the screen pays for one query a sample.
    var testingRowsDescription: String {
        guard let surface else { return "" }
        let state = surface.scrollState
        let all = surface.readViewportRowsForTesting() ?? []
        let rows = all.prefix(3)
        let held = surface.redrawSettleFrame == nil ? 0 : 1
        let sets = surface.viewportOffsetSetsForTesting
        let unheld = surface.unheldViewportOffsetSetsForTesting
        // The viewport's rows with anything on them: a full-screen program's repaint drawn whole fills them all.
        let filled = all.filter { !$0.isEmpty }.count
        let head = "\(state.offset)/\(state.maxRow)/\(state.len) held=\(held) sets=\(sets) unheld=\(unheld) filled=\(filled)"
        return ([head] + rows)
            .joined(separator: "\n")
    }

    /// For UI tests (`terminal.pane.document`): the scroll view's content height and offset, the surface view's
    /// frame in it, the container's size, the held redraw frame's top in the pane (`heldY`, -1 with none held), and
    /// the cursor's left edge on the screen (`cursorX`), in points.
    var testingDocumentDescription: String {
        let frame = surface?.view.frame ?? .zero
        func points(_ value: CGFloat) -> String { String(format: "%.1f", value) }
        let rows = currentFrameRows()
        return "contentHeight=\(points(scrollView.contentSize.height));offsetY=\(points(scrollView.contentOffset.y));"
            + "surfaceX=\(points(frame.minX));surfaceY=\(points(frame.minY));"
            + "surfaceWidth=\(points(frame.width));surfaceHeight=\(points(frame.height));"
            + "width=\(points(bounds.width));height=\(points(bounds.height));"
            + "slide=\(points(slide.offset));cover=\(points(coverHeight));"
            + "cursorBottom=\(points(rows?.cursorBottom ?? -1));contentBottom=\(points(rows?.contentBottom ?? -1));"
            + "cellHeight=\(points(surface.map(cellHeight(for:)) ?? 0));"
            + "screenY=\(points(convert(bounds.origin, to: nil).y));"
            + "window=\(points(scrollWindowHeight));"
            + "travel=\(points(surface.flatMap { gridTravel(for: $0) } ?? 0));"
            + "gridRest=\(points(surface.flatMap { grid in grid.gridScroll.restRows.map { CGFloat($0) * cellHeight(for: grid) } } ?? -1));"
            + "slideRest=\(points(surface.flatMap { pane in pane.gridScroll.slideRestRows.map { CGFloat($0) * cellHeight(for: pane) } } ?? -1));"
            + "fit=\(String(format: "%.3f", transform.a));"
            + "screenWidth=\(points(convert(bounds, to: nil).width));"
            + "cursorScreenBottom=\(points(cursorScreenBottom(rows?.cursorBottom)));"
            + "cursorX=\(points(cursorScreenX()));"
            + testingHeldDescription
    }

    /// For UI tests: the cursor cell's left edge on the screen, through any pan or scale; -1 with no cursor shown.
    private func cursorScreenX() -> CGFloat {
        guard let surface, let cell = surface.controlSurface.cursorGeometry() else { return -1 }
        return surface.view.convert(cell, to: nil).minX
    }

    /// For UI tests: the cursor row's bottom on the screen, through any scale the pane is fitted at; -1 with no cursor.
    private func cursorScreenBottom(_ cursorBottom: CGFloat?) -> CGFloat {
        guard let cursorBottom, cursorBottom >= 0, let surface else { return -1 }
        let inPane = surface.view.frame.minY - scrollView.contentOffset.y + cursorBottom
        return convert(CGPoint(x: 0, y: inPane), to: nil).y
    }

    /// For the scroll soak (`GhosttyScrollFrameProbe`): the picture this frame, read from the viewport rows of the
    /// frame on screen (`GhosttyPublishedFrameRows`) and where the pane's visible part falls on them. Nil with no surface; `picture` nil while a synchronized update
    /// keeps the terminal from drawing, when the screen still shows the frame before.
    func scrollFrameForTesting(time: Double) -> (frame: GhosttyScrollFrame, hasPicture: Bool, layout: String)? {
        guard let surface else { return nil }
        let state = surface.scrollState
        let cell = max(cellHeight(for: surface), 1)
        let top = convert(CGPoint(x: 0, y: 0), to: surface.view).y
        let bottom = pictureBottom(in: surface.view, window: scrollWindowHeight)
        let finger = fingerState
        var frame = GhosttyScrollFrame(
            time: time, topLine: nil, fromTop: Double(state.offset) + Double(top / cell), region: .grid,
            blankRows: 0, visibleRows: 0, touching: finger.touching, decelerating: finger.coasting,
            held: surface.redrawSettleFrame != nil,
            travel: Double(gridTravel(for: surface) ?? 0),
            slide: Double(slide.offset)
        )
        frame.liveOffset = surface.controlSurface.interactionState().scrollState.offset
        frame.viewportSets = surface.viewportSetsForTesting
        let layout = "\(Int(bounds.width))x\(Int(bounds.height))/\(state.len)"
        let shown = readPublishedFrameRows()
        // Rows renumbered since the frame drew them: not this frame's, so no reading rather than a guess.
        if shown?.isUnknown == true { return nil }
        guard let shown, !shown.rows.isEmpty else { return (frame, false, layout) }
        let rows = shown.rows
        // Where the frame's rows start, not the terminal's newer viewport, which the frame may not show yet.
        frame.fromTop = Double(shown.offset) + Double(top / cell)
        let visible = rows[Self.visibleRows(top: top, bottom: bottom, cell: cell, count: rows.count)]
        let first = visible.startIndex
        let last = visible.endIndex - 1
        frame.visibleRows = visible.count
        frame.blankRows = visible.filter { $0.allSatisfy(\.isWhitespace) }.count
        frame.topLine = Self.lineNumber(in: rows[first])
        // A simulated alternate screen's first row (`SimulatedTmuxServer.alternateTopMarker`), which belongs at the
        // picture's top.
        frame.alternateTopRow = rows.firstIndex { $0.hasPrefix(SimulatedTmuxServer.alternateTopMarker) }.map { $0 - first }
        let lastContent = rows.lastIndex { !$0.allSatisfy(\.isWhitespace) } ?? 0
        let inHistory = state.total > state.len && state.offset < state.total - state.len
        frame.region = inHistory ? .history : (last >= lastContent ? .bottom : .grid)
        return (frame, true, layout)
    }

    /// The rows of a viewport of `count` rows that the picture shows, from its top and bottom in the surface's points.
    /// A row showing less than `sliver` of itself isn't on the picture: at rest the top sits on a row's edge, and the
    /// point math puts it a hair either side of it from frame to frame.
    nonisolated static func visibleRows(top: CGFloat, bottom: CGFloat, cell: CGFloat, count: Int) -> ClosedRange<Int> {
        let first = min(max(Int(floor(top / cell + sliver)), 0), count - 1)
        let last = min(max(Int(ceil(bottom / cell - sliver)) - 1, first), count - 1)
        return first...last
    }

    /// The part of a row, under a pixel, below which the picture doesn't show it.
    nonisolated static let sliver: CGFloat = 0.01

    /// Every row of a viewport of `count` rows from Ghostty's text of it, which leaves out the blank rows at its end:
    /// a blank history line on the bottom row is still a row the screen shows.
    nonisolated static func viewportRows(_ read: [String], count: Int) -> [String] {
        read + Array(repeating: "", count: max(count - read.count, 0))
    }

    struct PublishedRows {
        var rows: [String]
        var offset: UInt64
        /// The frame's rows were renumbered before they could be read (`rowsKeepTheirNumbers`): the frame is skipped.
        var isUnknown = false
    }

    /// The rows of the frame on screen, every one of the viewport's, and the viewport's offset with them. From a kit
    /// that sends each frame's scroll state, the rows that frame drew, read by number; otherwise the terminal's as of
    /// the first read after the renderer published it, or, with no renderer layer to hear publish from, the
    /// terminal's now.
    @discardableResult
    private func readPublishedFrameRows() -> PublishedRows? {
        let read = { [weak self] (drawnAt: GhosttySurfaceScrollState?) -> PublishedRows? in
            guard let surface = self?.surface else { return nil }
            let state = surface.controlSurface.interactionState().scrollState
            guard let drawnAt else {
                guard let rows = surface.readViewportRowsForTesting() else { return nil }
                return PublishedRows(rows: Self.viewportRows(rows, count: Int(state.len)), offset: state.offset)
            }
            guard GhosttyPublishedFrameRows<PublishedRows>.rowsKeepTheirNumbers(drawnAt: drawnAt, now: state) else {
                return PublishedRows(rows: [], offset: drawnAt.offset, isUnknown: true)
            }
            guard let rows = surface.readScreenRowsForTesting(drawnAt: drawnAt) else { return nil }
            return PublishedRows(rows: Self.viewportRows(rows, count: Int(drawnAt.len)), offset: drawnAt.offset)
        }
        guard let layer = observedRendererLayer else { return read(nil) }
        return publishedFrameRows.rows(hasPicture: layer.contents != nil, read: read)
    }

    /// The number of a numbered line the simulated server prints (`pane N line K`), from the row's first `line K`.
    static func lineNumber(in row: String) -> Int? {
        guard let range = row.range(of: "line ") else { return nil }
        let digits = row[range.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }
#endif

    func detachSurfaceIfNeeded(_ surface: GhosttyManagedSurface) {
        guard self.surface === surface else { return }
        // A pane the kept terminal holds keeps its view, and its callbacks, which are the kept terminal's now.
        let heldElsewhere = endKeptClaim(on: surface)
        haltPhysicsScroll()
        if !heldElsewhere { releaseCallbacks(of: surface) }
        self.surface = nil
        laidOutDocumentState = nil
        observeRendererFrames()
        synchronizeRedrawSettle()
        submitRouteForwardedMouseScroll = nil
        submitRouteForwardedMousePosition = nil
        lastAppliedScrollRoute = nil
        resetViewportScrollInteractionState()
        guard !heldElsewhere else { return }
        surface.view.isHidden = true
        surface.view.removeFromSuperview()
    }

    func detachCurrentSurfaceForRemoval() {
        guard let surface else { return }
        detachSurfaceIfNeeded(surface)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === physicsScrollView {
            forwardPhysicsScrollDelta()
            return
        }

#if DEBUG
        GhosttyScrollTrace.note("dsc", scrollTraceGeometry)
#endif
        pinSurfaceToVisibleBounds()
        guard !isApplyingProgrammaticUpdate else { return }
        guard surface?.scrollRoute == .viewport else { return }

        Self.signposter.emitEvent("Viewport offset", "\(scrollView.contentOffset.y, format: .fixed(precision: 1))")
        // The surface view stays pinned to the visible bounds, so only Ghostty's next frame moves the rows.
        // Scrolling it now, in the same turn as the scroll view, gives that frame the offset the scroll view
        // shows; waiting for a display link tick drops a frame whenever the tick runs first.
        surface?.refreshKeptPlace()
        scrollSurface(toContentOffsetY: scrollView.contentOffset.y)
        noteNewRowsBelow()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if scrollView === physicsScrollView {
            if physicsScrollView.isDecelerating {
                lastMomentumCatchAt = CACurrentMediaTime()
            }
            beginPhysicsGesture()
            return
        }

        guard surface?.scrollRoute == .viewport else { return }
#if DEBUG
        GhosttyScrollTrace.note("dbg", scrollTraceGeometry)
#endif
        cancelSlideAnimation()
        surface?.releaseHeldAnchor()
        isUserViewportScrolling = true
        // The drag moves Ghostty's viewport itself, placing the frames drawn before it where they belong: from the
        // place without a pin, and no pin moves it under the finger until the scroll rests.
        surface?.settlePinForDrag()
        surface?.updateGridScroll { $0.holdPin() }
        endViewportScrollSignpost()
        viewportScrollSignpost = Self.signposter.beginInterval("Viewport scroll")
    }

    /// A scroll of the pane's history comes to rest on a whole row, so no row is left cut at the screen's
    /// bottom edge (`GhosttyPaneScrollGeometry.restingContentOffsetY`).
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        guard scrollView === self.scrollView, let surface, surface.scrollRoute == .viewport else { return }
        let maxOffset = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let cellHeight = cellHeight(for: surface)
        let target = GhosttyPaneScrollGeometry.restingContentOffsetY(
            target: targetContentOffset.pointee.y,
            cellHeight: cellHeight,
            maxContentOffsetY: maxOffset,
            slide: scrollView.contentInset.bottom
        )
        targetContentOffset.pointee.y = target
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === physicsScrollView {
            if !decelerate {
                endPhysicsGesture(phase: .ended)
            }
            return
        }

        guard surface?.scrollRoute == .viewport else { return }
#if DEBUG
        GhosttyScrollTrace.note("den", "dec=\(decelerate ? 1 : 0) \(scrollTraceGeometry)")
#endif
        guard !decelerate else { return }
        finishUserViewportScroll()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === physicsScrollView {
            // Deceleration ending while a touch is tracking means that
            // touch caught the fling (a natural end has no touch).
            if physicsScrollView.isTracking {
                lastMomentumCatchAt = CACurrentMediaTime()
            }
            endPhysicsGesture(phase: .ended)
            return
        }

        guard surface?.scrollRoute == .viewport else { return }
        finishUserViewportScroll()
    }

    /// Whether every drag scrolls this pane's history while the window pans sideways: over a terminal wider than
    /// the screen (`GhosttySurfacePanGesture.axis(forTranslation:currentAxis:allowsDiagonal:)`). The scroll views'
    /// directional lock is off then, so a mostly sideways drag still scrolls by its rise and fall.
    var allowsDiagonalScroll = false {
        didSet {
            guard allowsDiagonalScroll != oldValue else { return }
            scrollView.isDirectionalLockEnabled = !allowsDiagonalScroll
            physicsScrollView.isDirectionalLockEnabled = !allowsDiagonalScroll
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === physicsScrollView.panGestureRecognizer else { return true }
        guard surface?.scrollRoute != .viewport else { return false }

        let pan = physicsScrollView.panGestureRecognizer
        return GhosttySurfacePanGesture.routeForwardingScrollShouldBegin(
            forVelocity: pan.velocity(in: self),
            translation: pan.translation(in: self),
            allowsDiagonal: allowsDiagonalScroll
        )
    }


    private func configure() {
        clipsToBounds = true
        backgroundColor = .clear

        scrollView.delegate = self
#if DEBUG
        scrollTraceObservations = makeScrollTraceObservations()
#endif
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.isDirectionalLockEnabled = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.bounces = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        addSubview(scrollView)

        contentView.backgroundColor = .clear
        scrollView.addSubview(contentView)

        physicsScrollView.delegate = self
        physicsScrollView.backgroundColor = .clear
        physicsScrollView.contentInsetAdjustmentBehavior = .never
        physicsScrollView.isDirectionalLockEnabled = true
        physicsScrollView.showsVerticalScrollIndicator = false
        physicsScrollView.showsHorizontalScrollIndicator = false
        physicsScrollView.alwaysBounceVertical = false
        physicsScrollView.alwaysBounceHorizontal = false
        addSubview(physicsScrollView)
        // The physics view is hit-test transparent; its pan tracks
        // touches on the container while driving the scroll view's
        // native deceleration.
        addGestureRecognizer(physicsScrollView.panGestureRecognizer)

        rendererRecoveryImageView.backgroundColor = .clear
        rendererRecoveryImageView.contentMode = .scaleToFill
        rendererRecoveryImageView.isUserInteractionEnabled = false
        rendererRecoveryImageView.isHidden = true
        addSubview(rendererRecoveryImageView)

        // Over the recovery picture: a pane yet to draw its first frame counts as a renderer away, whose fill
        // would hide the frame a switch to it holds (`TerminalPaneRenderer.screenSurface`).
        redrawSettleImageView.contentMode = .topLeft
        redrawSettleImageView.clipsToBounds = true
        redrawSettleImageView.isUserInteractionEnabled = false
        redrawSettleImageView.isHidden = true
        redrawSettleImageView.accessibilityIdentifier = "terminal.redraw.settle"
        redrawSettleImageView.layer.addSublayer(redrawSettlePictureLayer)
        addSubview(redrawSettleImageView)
    }

    private func synchronizeRendererRecovery() {
        // A recovered renderer publishes on a new layer.
        observeRendererFrames()
        guard let surface else {
            rendererRecoveryImageView.image = nil
            rendererRecoveryImageView.isHidden = true
            isUserInteractionEnabled = true
            return
        }
        rendererRecoveryImageView.image = surface.rendererRecoverySnapshot.map {
            UIImage(cgImage: $0, scale: displayScale, orientation: .up)
        }
        rendererRecoveryImageView.backgroundColor = surface.rendererRecoverySnapshot == nil
            && !surface.rendererIsAvailable
            ? surface.view.backgroundColor
            : .clear
        rendererRecoveryImageView.isHidden = surface.rendererIsAvailable
        isUserInteractionEnabled = surface.rendererIsAvailable
    }

    @discardableResult
    private func synchronizeRoute() -> Bool {
        let route = surface?.scrollRoute ?? .viewport
        let didChangeRoute = route != lastAppliedScrollRoute
        lastAppliedScrollRoute = route
        let usesNativeViewportScroll = route == .viewport
        scrollView.isScrollEnabled = usesNativeViewportScroll
        scrollView.showsVerticalScrollIndicator = usesNativeViewportScroll
        physicsScrollView.panGestureRecognizer.isEnabled = !usesNativeViewportScroll
        if usesNativeViewportScroll {
            haltPhysicsScroll()
        } else if didChangeRoute {
            // Route changed between forwarded modes (e.g. the app
            // toggled mouse reporting): momentum for the old mode must
            // not become input for the new one.
            haltPhysicsScroll()
            resetViewportScrollInteractionState()
        }
        return didChangeRoute
    }

    private func synchronizeFromSurface() {
        guard let surface else { return }
        GhosttyScrollSyncCounter.shared.note()
        synchronizeRoute()
        let restored = surface.takeRestoredPlace() && isActiveViewportScrollInteraction

        let viewportHeight = max(scrollWindowHeight, 1)
        let cellHeight = cellHeight(for: surface)
        if !isActiveViewportScrollInteraction { updateGridTravel() }
        let travel = gridTravel(for: surface)
        // Mid-drag, rows pushed into the history come into the document with the frame that shows them: in the tall
        // grid, and on the short screen, where a finger in the slide's room holds its rows by the lift until the rows
        // that came take it up (`holdViewportUnderFinger`).
        let documentState = documentState(of: surface)
        laidOutDocumentState = documentState
        dragDocumentState = isActiveViewportScrollInteraction ? documentState : nil
        let contentHeight = GhosttyPaneScrollGeometry.documentHeight(
            viewportHeight: viewportHeight,
            cellHeight: cellHeight,
            state: documentState,
            gridTravel: travel
        )
        let contentSize = CGSize(width: max(bounds.width, 1), height: contentHeight)
        let maxOffsetY = max(0, contentHeight - viewportHeight)
#if DEBUG
        GhosttyScrollTrace.note(
            "syn",
            "act=\(isActiveViewportScrollInteraction ? 1 : 0) restored=\(restored ? 1 : 0)"
                + " doc=\(GhosttyScrollTrace.text(contentHeight)) \(GhosttyScrollTrace.text(documentState))"
                + " live=\(GhosttyScrollTrace.text(surface.scrollState))"
                + " travel=\(GhosttyScrollTrace.text(travel ?? -1))"
                + " y=\(GhosttyScrollTrace.text(scrollView.contentOffset.y))"
        )
#endif

        if isActiveViewportScrollInteraction {
            if restored {
                apply(placeRebase(of: surface), to: surface, contentSize: contentSize)
            } else { synchronizeContentSize(contentSize) }
            holdViewportUnderFinger(surface, cellHeight: cellHeight, travel: travel)
            pinSurfaceToVisibleBounds()
            noteNewRowsBelow()
            return
        }

        if !isPlacingSlide {
            // A slide this change brings while the keyboard moves goes with the keyboard, from the rows' places at
            // the slide before it, as one a frame or the cover brings does.
            let previousSlide = slide
            if updateSlide(), GhosttyKeyboardFrameTracker.shared.runningAnimation(at: CACurrentMediaTime()) != nil {
                synchronizeSlide(from: previousSlide)
                return
            }
        }
        withProgrammaticScrollSynchronization {
            synchronizeContentSize(contentSize)
            if scrollView.contentInset.bottom != slide.offset {
                scrollView.contentInset.bottom = slide.offset
            }
            var offsetY = GhosttyPaneScrollGeometry.contentOffsetY(
                for: Self.layoutState(of: surface),
                cellHeight: cellHeight,
                maxContentOffsetY: maxOffsetY,
                gridTravel: travel ?? 0,
                gridRest: surface.gridScroll.restRows.map { CGFloat($0) * cellHeight },
                pinLift: surface.gridScroll.pinAwaitsFrame
                    ? nil : surface.gridScroll.pinLiftRows.map { CGFloat($0) * cellHeight }
            )
            // At the bottom the scroll view rests past its content by the slide, which lifts the surface; a rest in
            // the slide's room by what is left of it.
            if isAtFollowedBottom(surface) {
                offsetY = maxOffsetY + slide.offset
            } else if let rows = slideRestRows(of: surface, cellHeight: cellHeight) {
                offsetY = maxOffsetY + slide.offset - CGFloat(rows) * cellHeight
            }
            applyProgrammaticContentOffset(CGPoint(x: 0, y: offsetY))
            lastSentViewportScrollPosition = GhosttyPaneScrollGeometry.position(for: surface.scrollState)
            pinSurfaceToVisibleBounds()
        }
        noteNewRowsBelow()
    }

    /// Tells the surface whether the view shows the followed bottom, the scroll view's end and the slide's room past
    /// it, within half a row, for the scroll to bottom button's count of rows output added below it.
    private func noteNewRowsBelow() {
        guard let surface else { return }
        let cellHeight = cellHeight(for: surface)
        let end = max(0, scrollView.contentSize.height - scrollWindowHeight) + slide.offset
        surface.noteNewRowsBelow(showsFollowedBottom: scrollView.contentOffset.y >= end - cellHeight / 2)
    }

    /// Under a finger at the bottom, Ghostty's viewport follows new output by itself, down by the rows that came; the
    /// user chose that the lines under the finger stay, and the new ones wait below. The rows came into the document
    /// below the offset, which stays, so Ghostty's viewport goes back to the row the offset now maps to: the row the
    /// finger held, less what of the slide's lift the new rows took up. A slide's room taller than the rows that came
    /// leaves the viewport at its bottom, lifted that much less. Ghostty is then above its bottom and keeps its place
    /// as more come, and the finger's lift leaves an ordinary place in the history.
    private func holdViewportUnderFinger(_ surface: GhosttyManagedSurface, cellHeight: CGFloat, travel: CGFloat?) {
        let state = surface.scrollState
        guard (travel ?? 0) == 0, state.offset >= state.maxRow,
              let sent = lastSentViewportScrollPosition, state.maxRow > sent.row
        else { return }
        VoiceMuxLog.debug(.terminal, "pane.heldUnderDrag", ["rows": Int(state.maxRow - sent.row)])
#if DEBUG
        GhosttyScrollTrace.note("snd", "s=finger sentRow=\(sent.row) \(GhosttyScrollTrace.text(state))")
#endif
        // The offset maps to its row in the document with the rows that came, the live state's: the drag's document
        // waits for the frame that shows them, which comes after the state has them, and its end is still where the
        // finger is, which would map to the new bottom. Rows keep their numbers from the history's top, so the
        // offset is the same row in either document.
        let viewportHeight = max(scrollWindowHeight, 1)
        let maxOffsetY = max(0, GhosttyPaneScrollGeometry.documentHeight(
            viewportHeight: viewportHeight, cellHeight: cellHeight, state: state, gridTravel: travel
        ) - viewportHeight)
        guard let position = GhosttyPaneScrollGeometry.position(
            forContentOffsetY: scrollView.contentOffset.y, cellHeight: cellHeight, state: state,
            maxContentOffsetY: maxOffsetY, gridTravel: travel ?? 0
        ) else { return }
        lastSentViewportScrollPosition = position
        surface.scrollToPosition(row: position.row, cellOffset: position.cellOffset)
    }

    /// How far above the scroll window's top the surface's top sits, in points, without the slide's lift: its travel
    /// and the window's way down the tall grid. A switch away from the pane holds its frame there over the pane
    /// arriving (`GhosttyManagedSurface.redrawSettleFrameRise`).
    private(set) var surfaceRise: CGFloat = 0

    func pinSurfaceToVisibleBounds() {
        guard let surface else { return }
        guard let viewportSize = GhosttyPaneScrollGeometry.displayViewportSize(for: bounds) else { return }

        pinSurfaceToVisibleBounds(surface: surface, viewportSize: viewportSize)
    }

    private func pinSurfaceToVisibleBounds(
        surface: GhosttyManagedSurface,
        viewportSize: CGSize
    ) {
        // In the slide's room past the content's bottom the surface rises with the offset. Hit testing follows the
        // surface's frame.
        let offsetY = scrollView.contentOffset.y
        let maxOffsetY = scrollView.contentSize.height - scrollWindowHeight
        let lift = GhosttyPaneScrollGeometry.surfaceLift(
            contentOffsetY: offsetY,
            maxContentOffsetY: maxOffsetY,
            slide: slide.offset
        )
        // In the tall grid's region the surface stays at the grid's top row while the offset moves the window down
        // it; the slide's lift comes off on top of that.
        var surfaceTop = GhosttyPaneScrollGeometry.surfaceOrigin(
            forContentOffsetY: offsetY, maxContentOffsetY: maxOffsetY, gridTravel: gridTravel(for: surface) ?? 0
        )
        // Pinned ahead of a rest, once a frame drawn at the pinned viewport is on screen: the surface's top, that
        // viewport's top row, sits the lift above the window's.
        if !isActiveViewportScrollInteraction, !surface.gridScroll.pinAwaitsFrame,
           let pinLift = surface.gridScroll.pinLiftRows {
            surfaceTop = offsetY - CGFloat(pinLift) * cellHeight(for: surface)
        }
        // Mid-drag, where the frame on screen drew its rows, when it drew them a row or more from the row the drag
        // asked for and still covers the window there.
        if isActiveViewportScrollInteraction, lift == 0 {
            surfaceTop = GhosttyPaneScrollGeometry.surfaceTop(
                layoutTop: surfaceTop, shownFrame: surface.shownFrameScrollState, live: surface.scrollState,
                cellHeight: cellHeight(for: surface), surfaceHeight: viewportSize.height,
                windowTop: offsetY, windowBottom: offsetY + min(max(bounds.height - coverHeight, 0), scrollWindowHeight),
                maxContentOffsetY: maxOffsetY
            )
        }
        // The held redraw frame and the recovery picture stand in for the surface, so they sit where it does. A
        // switch's frame of the pane left sits where that pane showed it (`redrawSettleFrameRise`).
        surfaceRise = offsetY - surfaceTop
        let shown = GhosttyPaneScrollGeometry.surfaceFrameInPane(viewportSize: viewportSize, lift: lift + surfaceRise)
        let held = surface.redrawSettleFrameRise.map {
            GhosttyPaneScrollGeometry.surfaceFrameInPane(viewportSize: viewportSize, lift: lift + $0)
        } ?? shown
        placeHeldPicture(surface: surface, viewportSize: viewportSize, lift: lift, held: held)
        noteHeldPictureMove(surface: surface, lift: lift)
        if rendererRecoveryImageView.frame != shown { rendererRecoveryImageView.frame = shown }
        let origin = CGPoint(x: scrollView.contentOffset.x, y: surfaceTop - lift)
        let frame = CGRect(origin: origin, size: viewportSize)
        guard surface.view.frame != frame else { return }
        surface.view.frame = frame
    }

    private func applyProgrammaticContentOffset(_ offset: CGPoint) {
        guard scrollView.contentOffset != offset else { return }
#if DEBUG
        GhosttyScrollTrace.noteSet("sync", from: scrollView.contentOffset.y, to: offset.y)
#endif
        scrollView.setContentOffset(offset, animated: false)
    }

    func synchronizeContentSize(_ contentSize: CGSize) {
        guard scrollView.contentSize != contentSize else { return }
        scrollView.contentSize = contentSize
        contentView.frame = CGRect(origin: .zero, size: contentSize)
    }

    func withProgrammaticScrollSynchronization(_ body: () -> Void) {
        // Stopping a deceleration ends it at once, and its end synchronizes again inside this one.
        let wasApplying = isApplyingProgrammaticUpdate
        isApplyingProgrammaticUpdate = true
        body()
        isApplyingProgrammaticUpdate = wasApplying
    }

    private static func isAtBottom(_ state: GhosttySurfaceScrollState) -> Bool {
        state.offset >= state.maxRow
    }

    /// The scroll state the pane is laid out at (`GhosttyManagedSurface.placeScrollState`).
    private static func layoutState(of surface: GhosttyManagedSurface) -> GhosttySurfaceScrollState {
        surface.placeScrollState
    }

    // MARK: Tall grid

    /// The scroll view's height: the pane's, or its part above the screen's bottom edge with the tall screen.
    var scrollWindowHeight: CGFloat { tallWindowHeight ?? bounds.height }

    /// The window the pane's place on the screen gives it now (`GhosttyPaneScrollGeometry.scrollWindowHeight`). Only
    /// the tall screen's panes run past the screen's bottom edge, so with it off the window is the pane. The flag is
    /// the static `TmuxClientSizePolicy.tallScreenEnabled`, the one source the screen model's copy starts from (only
    /// tests change that copy). The pane needs no runtime switch of its own: at a factor of 1 (a split window, or a
    /// factor setting of 1) the mapping is today's (`GhosttyPaneTallGridTests.testAtAFactorOfOneTheMappingIsTodays`).
    private func measuredScrollWindowHeight() -> CGFloat {
        guard TmuxClientSizePolicy.tallScreenEnabled, window != nil, let surface,
              TerminalTopOverscan.screenBottom > 0
        else { return bounds.height }
        let screenBottom = convert(CGPoint(x: 0, y: TerminalTopOverscan.screenBottom), from: nil).y - bounds.minY
        return GhosttyPaneScrollGeometry.scrollWindowHeight(
            paneHeight: bounds.height, screenBottom: screenBottom, cellHeight: cellHeight(for: surface)
        )
    }

    /// How far the surface travels up in the document at the followed bottom, in points; nil for a pane the scroll
    /// view shows whole.
    func gridTravel(for surface: GhosttyManagedSurface) -> CGFloat? {
        guard tallWindowHeight != nil else { return nil }
        return CGFloat(surface.gridScroll.travelRows) * cellHeight(for: surface)
    }

    /// Whether the pane shows its followed bottom: Ghostty's viewport at its bottom row, and no rest in the tall
    /// grid's region above it or in the slide's room. A pin going back isn't: Ghostty's viewport is at its bottom
    /// already, but the frame on screen is still the pinned one, laid out at its pinned row.
    private func isAtFollowedBottom(_ surface: GhosttyManagedSurface) -> Bool {
        Self.isAtBottom(surface.scrollState) && (tallWindowHeight == nil || surface.gridScroll.restRows == nil)
            && surface.gridScroll.slideRestRows == nil && surface.gridScroll.pinReturnRow == nil
    }

    /// The rows up from the slid bottom where the user's scroll rests in the slide's room, while Ghostty's viewport
    /// is at its bottom with no rest in the grid. A slide that shrank under it (the keyboard going down) leaves the
    /// rest no room, and the pane follows its bottom again.
    private func slideRestRows(of surface: GhosttyManagedSurface, cellHeight: CGFloat) -> UInt64? {
        guard let rows = surface.gridScroll.slideRestRows, Self.isAtBottom(surface.scrollState),
              tallWindowHeight == nil || surface.gridScroll.restRows == nil
        else { return nil }
        guard cellHeight > 0, CGFloat(rows) * cellHeight <= slide.offset + cellHeight / 2 else {
            surface.updateGridScroll { $0.follow() }
            return nil
        }
        return rows
    }

    /// The travel the frame on screen asks for, in rows (`GhosttyPaneScrollGeometry.gridTravel`), with its used rows
    /// above the toolbar; nil with no frame's rows to read.
    private func gridTravelRows(for surface: GhosttyManagedSurface) -> UInt64? {
        frameTravel(for: surface)?.target
    }

    /// `gridTravelRows`, and the rows the frame on screen uses (`GhosttyPaneScrollGeometry.usedRows`).
    private func frameTravel(for surface: GhosttyManagedSurface) -> (target: UInt64, used: UInt64?)? {
        let cellHeight = cellHeight(for: surface)
        guard cellHeight > 0, let rows = currentFrameRows() else { return nil }
        let travel = GhosttyPaneScrollGeometry.gridTravel(
            rows: rows,
            followTarget: coverVisibleHeight,
            windowHeight: scrollWindowHeight,
            surfaceHeight: bounds.height,
            cellHeight: cellHeight
        )
        return (
            UInt64(max(0, (travel / cellHeight).rounded())),
            GhosttyPaneScrollGeometry.usedRows(rows, cellHeight: cellHeight)
        )
    }

    /// Takes the frame on screen's travel while Ghostty's viewport is at its bottom (its frames show the active
    /// area then); true when the travel changed. A pane the scroll view shows whole travels nothing.
    @discardableResult
    private func updateGridTravel() -> Bool {
        guard let surface else { return false }
        guard tallWindowHeight != nil else {
            // Back from the tall screen (a factor of 1): nothing travels. Off screen the window isn't measured, and a
            // travel a reconnect carried in stays for it, and under a held frame it stays until the hold ends.
            guard window != nil, surface.gridScroll.travelRows > 0 || surface.gridScroll.restRows != nil
            else { return false }
            return surface.updateGridScroll { $0.leaveTallScreen() }
        }
        // A full-screen program's screen, until the client's rows for it arrive, is shown from its top too, from its
        // first frame.
        guard !showsAlternateScreen(surface) else {
            guard surface.gridScroll.travelRows > 0 || surface.gridScroll.restRows != nil else { return false }
            // Under a held frame the travel places the held picture: asking for none is remembered for its end.
            guard !surface.gridScroll.isFrozen else { return surface.updateGridScroll { $0.take(targetRows: 0) } }
            return surface.updateGridScroll { $0.stopTraveling() }
        }
        // A pin going back: the frame on screen was drawn at the pinned row, not the bottom, so it sets no travel.
        guard Self.isAtBottom(surface.scrollState), surface.gridScroll.pinReturnRow == nil,
              let (target, used) = frameTravel(for: surface)
        else { return false }
        let previous = surface.gridScroll.travelRows
        guard surface.updateGridScroll({ $0.take(targetRows: target, usedRows: used) }) else { return false }
        VoiceMuxLog.debug(.terminal, "pane.followed", [
            "travel_rows": Int(surface.gridScroll.travelRows),
            "previous_rows": Int(previous),
            "target_rows": Int(target),
        ])
        return true
    }

    /// The user's scroll came to rest: in the tall grid's region it stays there while output comes, and the travel is
    /// the frame on screen's again, smaller or not; at the followed bottom it follows, and the travel only grows.
    private func noteGridRest() {
        guard let surface, tallWindowHeight != nil, surface.scrollRoute == .viewport else { return }
        let cellHeight = cellHeight(for: surface)
        guard cellHeight > 0 else { return }
        let offsetY = scrollView.contentOffset.y
        let maxOffsetY = max(0, scrollView.contentSize.height - scrollWindowHeight)
        let seam = maxOffsetY - min(CGFloat(surface.gridScroll.travelRows) * cellHeight, maxOffsetY)
        let isAtBottom = Self.isAtBottom(surface.scrollState)
        var restRows: UInt64?
        if isAtBottom,
           !GhosttyPaneScrollGeometry.isAtBottom(
               contentOffsetY: offsetY, cellHeight: cellHeight, maxContentOffsetY: maxOffsetY
           ) {
            restRows = UInt64(max(0, ((offsetY - seam) / cellHeight).rounded()))
        }
        let target = isAtBottom ? gridTravelRows(for: surface) : nil
        surface.updateGridScroll { $0.userRest(atRows: restRows, targetRows: target) }
    }

    /// The user's scroll came to rest: in the slide's room (`GhosttyPaneScrollGeometry.restingContentOffsetY`, short
    /// of its end) it stays there while output comes, until the pane follows its bottom again.
    private func noteSlideRest() {
        guard let surface, surface.scrollRoute == .viewport else { return }
        let cellHeight = cellHeight(for: surface)
        let offsetY = scrollView.contentOffset.y
        let maxOffsetY = max(0, scrollView.contentSize.height - scrollWindowHeight)
        var rows: UInt64?
        if cellHeight > 0, slide.offset > 0, Self.isAtBottom(surface.scrollState),
           tallWindowHeight == nil || surface.gridScroll.restRows == nil,
           offsetY >= maxOffsetY - cellHeight / 2 {
            rows = UInt64(max(0, ((maxOffsetY + slide.offset - offsetY) / cellHeight).rounded()))
        }
        guard surface.updateGridScroll({ $0.restInSlide(rows: rows) }) else { return }
        VoiceMuxLog.debug(.terminal, "pane.slideRested", ["rows": Int(surface.gridScroll.slideRestRows ?? 0)])
    }

    // MARK: Slide

    /// Takes the cover and the latest frame's rows into the slide; true when it changed. While the pane is scrolled
    /// up its frames show history, so only the cover counts then. So it does under a held redraw frame: the slide
    /// places the held picture, as the travel does, and the frames drawn under it (a shell back from the alternate
    /// screen, its cursor deep in a tall grid that hasn't traveled yet) would lift the picture off its rows. The
    /// hold's end takes the frame on screen's rows with its travel.
    @discardableResult
    private func updateSlide() -> Bool {
        guard let surface else { return false }
        observeRendererFrames()
        // The slide works in the window: with the tall grid's surface moved up by its travel, so are its rows.
        let travel = gridTravel(for: surface) ?? 0
        var rows = isAtFollowedBottom(surface)
            ? currentFrameRows().map { GhosttyPaneScrollGeometry.rowsInWindow($0, gridTranslate: travel) }
            : nil
        let previous = slide.offset
        let cellHeight = cellHeight(for: surface)
        // A full-screen program on its alternate screen is shown from its top: it doesn't slide, from its first frame.
        let cover = showsAlternateScreen(surface) ? 0 : coverHeight
        if rows != nil, surface.gridScroll.isFrozen {
            var unheld = slide
            if unheld.update(
                rows: rows, cover: cover, visibleHeight: coverVisibleHeight, hiddenTop: coverHiddenTop,
                cellHeight: cellHeight
            ) {
                _ = surface.updateGridScroll { $0.refuseSlide(); return false }
            }
            rows = nil
        }
        guard slide.update(
            rows: rows,
            cover: cover,
            visibleHeight: coverVisibleHeight,
            hiddenTop: coverHiddenTop,
            cellHeight: cellHeight
        ) else { return false }
        VoiceMuxLog.debug(.terminal, "pane.slid", [
            "rows": cellHeight > 0 ? Int((slide.offset / cellHeight).rounded()) : 0,
            "previous_rows": cellHeight > 0 ? Int((previous / cellHeight).rounded()) : 0,
            "cover": Int(coverHeight.rounded()),
            "cursor_bottom": rows?.cursorBottom.map { Int($0.rounded()) } ?? -1,
            "since_cover_ms": Int(((CACurrentMediaTime() - coverChangedAt) * 1000).rounded()),
            "since_keyboard_ms": Int(((CACurrentMediaTime() - GhosttyKeyboardFrameTracker.shared.changedAt) * 1000).rounded()),
        ])
        return true
    }

    /// Watches the renderer's layer that the surface shows now, if it isn't already.
    private func observeRendererFrames() {
        let layer = surface.flatMap { GhosttyIOSurfaceFrame.rendererLayer(in: $0.view.layer) }
        guard layer !== observedRendererLayer || (layer != nil) != (rendererFrameObservation != nil) else { return }
        rendererFrameObservation = nil
        observedRendererLayer = layer
        lastFrameRowsData = nil
#if DEBUG
        publishedFrameRows = GhosttyPublishedFrameRows<PublishedRows>()
#endif
        guard let layer else { return }
        let owner = GhosttyPaneFrameObserverReference(self)
        // Ghostty sets a frame's rows and then its contents on main, so this runs in that step and the slide
        // moves with the frame. Any other thread hops.
        rendererFrameObservation = layer.observe(\.contents, options: []) { _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { owner.container?.deliverPublishedFrame() }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { owner.container?.deliverPublishedFrame() }
                }
            }
        }
    }

    /// Hands a published frame to `rendererDidPublishFrame`, at once. A test replaces it to hold a frame until after
    /// a change the frame shows has synchronized the pane, an order a frame whose contents reach main after its rows
    /// gives them.
    var publishedFrameHop: (_ frame: @escaping () -> Void) -> Void = { $0() }

    private func deliverPublishedFrame() {
        publishedFrameHop { [weak self] in self?.rendererDidPublishFrame() }
    }

    /// A new frame is on screen. Most frames leave its rows as they were, and change nothing here.
    private func rendererDidPublishFrame() {
        guard let layer = observedRendererLayer else { return }
        // After everything below, on every way out of it: most frames leave early.
        defer { clipToAlternateScreenRows(); onRendererFrame?() }
        let data = layer.value(forKey: GhosttyFrameRows.layerKey) as? Data
        let drawnAt = data.flatMap { try? GhosttyFrameRows($0) }?.scroll
#if DEBUG
        if GhosttyScrollFrameProbe.isEnabled {
            // The frame's rows are read just after this step, which may be inside the renderer's draw lock.
            publishedFrameRows.framePublished(scroll: drawnAt)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { _ = self?.readPublishedFrameRows() }
            }
        }
#endif
        // Rows pushed into the history move a rest in the grid with this frame, which draws them moved: by the scroll
        // state it was drawn at, when the kit sends it with the frame's rows (set before the frame's contents).
        surface?.rendererShowedFrame(scroll: drawnAt)
        // Mid-drag the surface goes where this frame drew its rows (`GhosttyPaneScrollGeometry.surfaceTop`), with it.
        if isActiveViewportScrollInteraction { pinSurfaceToVisibleBounds() }
        // Mid-drag, the frame that shows rows pushed into the history brings them into the document in its own step.
        if isActiveViewportScrollInteraction, let surface, let laidOut = dragDocumentState,
           GhosttyPaneScrollGeometry.dragState(
               live: surface.scrollState, shownFrame: surface.shownFrameScrollState, laidOut: laidOut
           ) != laidOut {
            synchronizeFromSurface()
        }
        guard data != lastFrameRowsData else { return }
        lastFrameRowsData = data
        guard !isActiveViewportScrollInteraction else { return }
        let previousSlide = slide
        let traveled = updateGridTravel()
        guard updateSlide() || traveled else { return }
        synchronizeSlide(from: previousSlide)
    }

    /// Shows a new slide. While the keyboard is still moving, the pane moves with it: the scroll view's offset, the
    /// surface and the pictures that stand in for it go to their new places on the keyboard's curve, for what is left
    /// of its move, rather than jumping there. Everything else is set at once, as is all of it when the keyboard isn't
    /// moving. The move starts from the places the frame on screen has at the `previous` slide: a frame that brought
    /// rows output added is laid out for them first, so its rows start where the last frame showed theirs, rather
    /// than at the last frame's places with the new rows in them (a step of those rows at the slide's start).
    private func synchronizeSlide(from previous: GhosttyPaneSlide) {
        let wasPlacingSlide = isPlacingSlide
        isPlacingSlide = true
        defer { isPlacingSlide = wasPlacingSlide }
        let now = CACurrentMediaTime()
        let move = GhosttyKeyboardFrameTracker.shared.runningAnimation(at: now)
        if move != nil, previous != slide {
            let next = slide
            slide = previous
            UIView.performWithoutAnimation { synchronizeFromSurface() }
            slide = next
        }
        let before = SlidePlaces(of: self)
        UIView.performWithoutAnimation { synchronizeFromSurface() }
        guard let move, let timing = GhosttySlideTiming(keyboard: move, now: now) else { return }
        let after = SlidePlaces(of: self)
        guard after != before else { return }
        withProgrammaticScrollSynchronization {
            // Back to where they were shown; the offset's pin sets the surface for the new slide, so it and the
            // pictures are put back after it.
            UIView.performWithoutAnimation { before.apply(to: self) }
            // Then to the new places in an animation. The offset's pin moves the surface and the pictures with it.
            // The caller may be in a pass with animations turned off, so they are on for this one.
            let animationsWereEnabled = UIView.areAnimationsEnabled
            UIView.setAnimationsEnabled(true)
            UIView.animate(withDuration: timing.duration, delay: 0, options: timing.options) {
                after.apply(to: self)
            }
            UIView.setAnimationsEnabled(animationsWereEnabled)
        }
        VoiceMuxLog.debug(.terminal, "pane.slideAnimated", [
            "duration_ms": Int((timing.duration * 1000).rounded()),
            "curve": move.curve,
            "distance": Int((after.offset.y - before.offset.y).rounded()),
        ])
    }

    /// Ends a slide moving with the keyboard at its end places, so a drag or the surface's own move starts from
    /// where the rows really are rather than from a picture of them on the way.
    private func cancelSlideAnimation() {
        let layers = [
            scrollView.layer, surface?.view.layer, redrawSettleImageView.layer, rendererRecoveryImageView.layer,
        ]
        for layer in layers.compactMap({ $0 }) {
            layer.removeAnimation(forKey: "bounds")
            layer.removeAnimation(forKey: "position")
        }
    }

    /// Where a slide puts the scroll view's offset, the surface and the pictures that stand in for it.
    private struct SlidePlaces: Equatable {
        var offset: CGPoint
        var surface: CGRect?
        var held: CGRect
        var recovery: CGRect

        @MainActor
        init(of container: GhosttyPaneScrollContainerView) {
            offset = container.scrollView.contentOffset
            surface = container.surface?.view.frame
            held = container.redrawSettleImageView.frame
            recovery = container.rendererRecoveryImageView.frame
        }

        @MainActor
        func apply(to container: GhosttyPaneScrollContainerView) {
#if DEBUG
            GhosttyScrollTrace.noteSet("slide", from: container.scrollView.contentOffset.y, to: offset.y)
#endif
            container.scrollView.contentOffset = offset
            if let surface { container.surface?.view.frame = surface }
            container.redrawSettleImageView.frame = held
            container.rendererRecoveryImageView.frame = recovery
        }
    }

    /// Whether the pane shows a full-screen program's screen (`GhosttyPaneScrollGeometry.showsAlternateScreen`).
    func showsAlternateScreen(_ surface: GhosttyManagedSurface) -> Bool {
        GhosttyPaneScrollGeometry.showsAlternateScreen(
            isOnAlternateScreen: surface.isOnAlternateScreen, frame: currentFrameRows()
        )
    }

    /// The rows of the frame on screen, in points; nil before the first frame or when they can't be read, which
    /// leaves the slide as it is.
    func currentFrameRows() -> GhosttyFrameRows? {
        guard let layer = observedRendererLayer, layer.contents != nil else { return nil }
        let value = layer.value(forKey: GhosttyFrameRows.layerKey)
        guard let data = value as? Data else {
            if value != nil {
                Self.logFrameRowsFailure(reason: "notData", error: nil)
            } else if Self.hasDecodedFrameRows {
                Self.logFrameRowsFailure(reason: "missing", error: nil)
            }
            return nil
        }
        do {
            let rows = try GhosttyFrameRows(data).points(scale: displayScale)
            Self.hasDecodedFrameRows = true
            return rows
        } catch {
            Self.logFrameRowsFailure(reason: "undecodable", error: error)
            return nil
        }
    }

    private static func logFrameRowsFailure(reason: String, error: (any Error)?) {
        guard loggedFrameRowsFailures.insert(reason).inserted else { return }
        VoiceMuxLog.error(.terminal, "frameRows.unreadable", ["reason": reason], error: error)
    }

    func cellHeight(for surface: GhosttyManagedSurface) -> CGFloat {
        let size = surface.controlSurface.currentSize()
        let scale = max(displayScale, 1)
        if size.cell_height_px > 0 {
            return CGFloat(size.cell_height_px) / scale
        }
        if surface.scrollState.len > 0 {
            return max(bounds.height, 1) / CGFloat(surface.scrollState.len)
        }
        return 0
    }

    private func resetViewportScrollInteractionState() {
        isUserViewportScrolling = false
        surface?.updateGridScroll { $0.releasePin() }
        endViewportScrollSignpost()
        lastSentViewportScrollPosition = nil
    }

    var isActiveViewportScrollInteraction: Bool {
        guard surface?.scrollRoute == .viewport else { return false }
        return isUserViewportScrolling ||
            scrollView.isTracking ||
            scrollView.isDragging ||
            scrollView.isDecelerating
    }

    /// Ends the user's drag or deceleration where it is, before the surface moves on its own (to the bottom).
    /// Ending it reports the scroll's offset once more, and the surface must not take that as a scroll back.
    private func stopViewportScroll() {
        cancelSlideAnimation()
        withProgrammaticScrollSynchronization {
            if scrollView.isTracking || scrollView.isDragging {
                // Turning the pan off and on cancels it, as for a scroll view whose touch was taken away.
                scrollView.panGestureRecognizer.isEnabled = false
                scrollView.panGestureRecognizer.isEnabled = true
            }
            // Setting the offset without animation stops a deceleration or an offset animation.
#if DEBUG
            GhosttyScrollTrace.noteSet("stop", from: scrollView.contentOffset.y, to: scrollView.contentOffset.y)
#endif
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        finishUserViewportScroll()
    }

    private func finishUserViewportScroll() {
        if isUserViewportScrolling { lastScrollStoppedAt = CACurrentMediaTime() }
        isUserViewportScrolling = false
        endViewportScrollSignpost()
        noteGridRest()
        surface?.updateGridScroll { $0.releasePin() }
        // A rest in the grid pins now, while output comes, before a burst can push it past the grid's top.
        surface?.pinAtGridRest()
        noteSlideRest()
        synchronizeFromSurface()
        // Where the scroll rests is the place a full clear of the pane puts back.
        surface?.noteScrollRested()
    }

    private func endViewportScrollSignpost() {
        guard let state = viewportScrollSignpost else { return }
        viewportScrollSignpost = nil
        Self.signposter.endInterval("Viewport scroll", state)
    }

    private func scrollSurface(toContentOffsetY offsetY: CGFloat) {
        guard let surface, surface.scrollRoute == .viewport else { return }
        let viewportHeight = max(scrollWindowHeight, 1)
        let maxOffsetY = max(0, scrollView.contentSize.height - viewportHeight)
        guard let position = GhosttyPaneScrollGeometry.position(
            forContentOffsetY: offsetY,
            cellHeight: cellHeight(for: surface),
            state: surface.scrollState,
            maxContentOffsetY: maxOffsetY,
            gridTravel: gridTravel(for: surface) ?? 0
        ) else {
            return
        }

        guard !position.approximatelyEquals(lastSentViewportScrollPosition) else { return }
#if DEBUG
        GhosttyScrollTrace.note(
            "snd",
            "s=scroll y=\(GhosttyScrollTrace.text(offsetY)) max=\(GhosttyScrollTrace.text(maxOffsetY))"
                + " row=\(position.row) cell=\(GhosttyScrollTrace.text(position.cellOffset))"
                + " lastRow=\(lastSentViewportScrollPosition.map { Int($0.row) } ?? -1)"
                + " \(GhosttyScrollTrace.text(surface.scrollState))"
        )
#endif
        lastSentViewportScrollPosition = position

        surface.scrollToPosition(
            row: position.row,
            cellOffset: position.cellOffset
        )
    }

    // MARK: Route-forwarded scroll physics

    /// A new drag, including catching a live deceleration. Closing any
    /// previous stream first keeps the event phases well-formed.
    private func beginPhysicsGesture() {
        if isPhysicsGestureActive {
            endPhysicsGesture(phase: .cancelled)
        }

        guard let surface, surface.scrollRoute != .viewport,
              submitRouteForwardedMouseScroll != nil
        else {
            haltPhysicsScroll()
            return
        }

        // Remote wheel reports are encoded at the pointer position, and the
        // terminal surface rejects a remote scroll with no pointer. Touch input
        // never moves the pointer, so anchor it at the touch point.
        let location = physicsScrollView.panGestureRecognizer.location(in: surface.view)
        GhosttyRuntimeTrace.diagnostics(
            "scroll.physics begin surface=\(ghosttyDiagnosticShortID(surface.id)) location=\(location.x),\(location.y) offset=\(physicsScrollView.contentOffset.y)"
        )
        _ = submitRouteForwardedMousePosition?(surface.id, location, [])

        let cellHeightPixels = max(cellHeight(for: surface), 1) * displayScale
        let ticksPerSecond = surface.scrollRoute == .altScreenCursor
            ? Self.maxAltScreenTicksPerSecond
            : Self.maxMouseReportTicksPerSecond
        let budgetUnitsPerSecond = ticksPerSecond
            * cellHeightPixels
            / physicsForwardingGesture.preciseScale
        GhosttyRuntimeTrace.diagnostics(
            "scroll.physics budget cellPts=\(cellHeight(for: surface)) scale=\(displayScale) cellPx=\(cellHeightPixels) unitsPerSec=\(budgetUnitsPerSecond)"
        )
        physicsDeltaBudget.rearm(unitsPerSecond: budgetUnitsPerSecond)
        physicsTailCutoff.reset()
        physicsVelocityGain.reset()
        physicsPeakMultiplier = 1
        physicsReportedOffsetY = physicsScrollView.contentOffset.y
        isPhysicsGestureActive = true
    }

    /// Convert the offset delta since the last callback into the same
    /// precise scroll events the contact pan produces. The route is
    /// revalidated on every delta: the remote app can change terminal
    /// modes mid-deceleration, and leftover momentum must not turn
    /// into input for whatever mode comes next.
    private func forwardPhysicsScrollDelta() {
        guard !isRecenteringPhysicsScroll, isPhysicsGestureActive else { return }

        guard let surface, surface.scrollRoute != .viewport,
              let submitRouteForwardedMouseScroll
        else {
            haltPhysicsScroll()
            return
        }

        let offsetY = physicsScrollView.contentOffset.y
        let reported = physicsReportedOffsetY ?? offsetY
        physicsReportedOffsetY = offsetY

        // Finger moving down drags the virtual offset down; positive
        // translation means scroll up, matching the contact pan.
        let delta = Double(reported - offsetY)
        let now = CACurrentMediaTime()

        // While decelerating (finger up), stop once the coast falls
        // below the cell-quantization floor: the remaining tail would
        // emit isolated whole-cell ticks hundreds of milliseconds
        // apart — jitter, not motion. Never cuts off an active drag.
        if physicsScrollView.isDecelerating,
           physicsTailCutoff.shouldStop(
               delta: delta,
               at: now,
               cellHeightPoints: Double(max(cellHeight(for: surface), 1))
           ) {
            GhosttyRuntimeTrace.diagnostics(
                "scroll.physics tailCutoff surface=\(ghosttyDiagnosticShortID(surface.id))"
            )
            haltPhysicsScroll()
            return
        }
        if !physicsScrollView.isDecelerating {
            physicsTailCutoff.reset()
        }

        // Velocity acceleration before the budget, so the per-route
        // tick cap bounds the effective output.
        let multiplier = physicsVelocityGain.multiplier(delta: delta, at: now)
        physicsPeakMultiplier = max(physicsPeakMultiplier, multiplier)
        let accelerated = delta * multiplier
        let budgeted = physicsDeltaBudget.clamp(accelerated, at: now)
        guard budgeted != 0 else { return }

        let events = physicsForwardingGesture.events(
            forTranslation: CGPoint(x: 0, y: budgeted),
            phase: .changed
        )
        for event in events {
            _ = submitRouteForwardedMouseScroll(surface.id, event)
        }
    }

    private func endPhysicsGesture(phase: GhosttySurfacePanGesture.Phase) {
        guard isPhysicsGestureActive else { return }
        isPhysicsGestureActive = false
        lastScrollStoppedAt = CACurrentMediaTime()
        physicsReportedOffsetY = nil

        if let surface, let submitRouteForwardedMouseScroll {
            let events = physicsForwardingGesture.events(
                forTranslation: .zero,
                phase: phase
            )
            for event in events {
                _ = submitRouteForwardedMouseScroll(surface.id, event)
            }
        } else {
            physicsForwardingGesture.reset()
        }

        GhosttyRuntimeTrace.diagnostics(
            "scroll.physics end surface=\(ghosttyDiagnosticShortID(surface?.id)) phase=\(phase) peakGain=\(String(format: "%.2f", physicsPeakMultiplier))"
        )
        recenterPhysicsScrollIfIdle()
    }

    /// Stop any tracking or deceleration immediately (route flips,
    /// surface detach, teardown) and close the local event stream.
    private func haltPhysicsScroll() {
        let wasMoving = physicsScrollView.isTracking ||
            physicsScrollView.isDragging ||
            physicsScrollView.isDecelerating
        if wasMoving {
            isRecenteringPhysicsScroll = true
            physicsScrollView.setContentOffset(physicsScrollView.contentOffset, animated: false)
            isRecenteringPhysicsScroll = false
        }
        if isPhysicsGestureActive {
            endPhysicsGesture(phase: .cancelled)
        } else if wasMoving {
            recenterPhysicsScrollIfIdle()
        }
    }

    /// Whether the pane is scrolling, or stopped a moment ago: a finger dragging its history or the program's
    /// scroll, or a fling still coasting. A touch now is part of the scroll or catches it; it presses nothing.
    func isScrolling(at now: TimeInterval = CACurrentMediaTime()) -> Bool {
        isUserViewportScrolling || scrollView.isDragging || scrollView.isDecelerating
            || isPhysicsGestureActive || physicsScrollView.isDragging || physicsScrollView.isDecelerating
            || GhosttySurfacePressFeedback.isJustStopped(lastScrollStoppedAt, now: now)
    }

    /// True exactly once for the tap produced by a fling-catch touch;
    /// consuming keeps an immediate deliberate follow-up tap clickable.
    func consumeMomentumCatchTap(at now: TimeInterval = CACurrentMediaTime()) -> Bool {
        guard let caughtAt = lastMomentumCatchAt else { return false }
        lastMomentumCatchAt = nil
        return now - caughtAt < Self.momentumCatchTapWindow
    }

    private func recenterPhysicsScrollIfIdle() {
        guard !physicsScrollView.isTracking,
              !physicsScrollView.isDragging,
              !physicsScrollView.isDecelerating
        else { return }

        let centered = CGPoint(x: 0, y: physicsScrollView.centeredContentOffsetY)
        guard physicsScrollView.contentOffset != centered else { return }
        isRecenteringPhysicsScroll = true
        physicsScrollView.setContentOffset(centered, animated: false)
        isRecenteringPhysicsScroll = false
        physicsReportedOffsetY = nil
    }

}

/// The container a renderer layer's observation reports to, held weakly so the observation never keeps it.
private final class GhosttyPaneFrameObserverReference: @unchecked Sendable {
    weak var container: GhosttyPaneScrollContainerView?

    init(_ container: GhosttyPaneScrollContainerView) {
        self.container = container
    }
}
