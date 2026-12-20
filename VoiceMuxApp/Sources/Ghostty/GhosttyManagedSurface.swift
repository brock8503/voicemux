import Foundation
import GhosttyKit
import OSLog
import UIKit

/// Pane input the composer awaits before sending what follows. The result says whether the backend delivered the input.
@MainActor
protocol TerminalPaneInputSink: AnyObject {
    func sendPasteAwaitingCommandCompletion(_ text: String) async -> Bool
    func sendKeyEventAwaitingCommandCompletion(_ event: GhosttySurfaceKeyEvent) async -> Bool
}

/// Stable screen-facing projection of one pane renderer. The renderer owns native lifetime and display updates; this
/// type contains only UIKit presentation state and direct terminal interaction forwarding.
@MainActor
final class GhosttyManagedSurface {
    let id: UUID
    let view: GhosttyKitSurfaceView
    private(set) var controlSurface: GhosttyKitControlSurface

    private weak var inputSink: (any TerminalPaneInputSink)?
    private(set) var isFocused = false
    private(set) var isVisible = false
    private(set) var rendererIsAvailable = true
    private(set) var rendererRecoverySnapshot: CGImage?
    private(set) var scrollState: GhosttySurfaceScrollState {
        didSet {
            #if DEBUG
            noteRedrawPosition(from: oldValue)
            #endif
        }
    }
    private(set) var scrollRoute: GhosttySurfaceScrollRoute
    /// The tall grid's part of the pane's scroll (`GhosttyPaneGridScroll`): how far the surface travels up at the
    /// followed bottom, and where the user rests in the grid region, which the pane's scroll container sets. A
    /// pane at today's size never travels.
    private(set) var gridScroll = GhosttyPaneGridScroll() {
        didSet { syncFollowLimit() }
    }
    /// Whether the pane's program is on its alternate screen (a full-screen program), as tmux confirms it
    /// (`TmuxAlternateScreenMonitor`): its screen is shown from its top, with no slide and no tall grid travel.
    var isOnAlternateScreen = false {
        didSet {
            guard isOnAlternateScreen != oldValue else { return }
            // The program's screen kept for a switch back is gone with it.
            if !isOnAlternateScreen { alternateFrameAsHidden = nil }
            if isOnAlternateScreen {
                // The place the user read in the history, if any: leaving puts it back.
                placeBeforeAlternateScreen = scrolledAnchor
            } else if let place = placeBeforeAlternateScreen {
                // Leaving can resize the pane (the rows above the keyboard, the tall rows), and the client then
                // recaptures it: the place is found again by its rows, as a reconnect's is. At the bottom, the bottom.
                placeBeforeAlternateScreen = nil
                _ = restore(place)
            }
            onScrollStateChange?()
        }
    }
    /// The place kept (`scrolledAnchor`) when the program went to its alternate screen.
    private var placeBeforeAlternateScreen: GhosttyKeptScrollAnchor?
    /// The rows tmux gives a full-screen program (`TmuxClientSizePolicy.rowsOnAlternateScreen`), nil: the rows it has.
    var alternateScreenRows: UInt32?
    /// Whether input went to the pane since its terminal last changed, so a move to the bottom since then
    /// is the user's.
    private var sentInputSinceTerminalChange = false
    /// A reconnect's restored place, kept for a while after the restore: the pane's program redraws, and tmux
    /// recaptures the pane, as the window goes back to this client's size, and each of those changes the
    /// terminal again. A change that moved the anchor's rows puts them back on screen; the policy says which
    /// changes did, and when the hold ends. Typing or a scroll of the user's ends it.
    private var heldAnchor: GhosttyHeldAnchorPolicy?
    /// Fires when the held place's found rows become stable, if no change comes first (`settleHeldAnchorIfStable`).
    private var heldAnchorStableTimer: DispatchWorkItem?

    /// How a restored place's wait for its rows ended (`onAnchorSettled`).
    enum AnchorSettlement: Equatable {
        case found
        case released(String)
    }

    /// Called once when a restored place that wasn't settled at first (`restore` returned true) is: its rows on
    /// screen and still for the policy's stable window, or its hold ended.
    var onAnchorSettled: ((AnchorSettlement) -> Void)?

    static let heldAnchorQuiet = GhosttyHeldAnchorPolicy.quiet
    static let heldAnchorLimit = GhosttyHeldAnchorPolicy.limit
    static let heldAnchorStableWindow = GhosttyHeldAnchorPolicy.stableWindow

    /// Where the user's scroll last came to rest above the bottom, with its top rows: the place a full clear of the
    /// pane (Claude Code clears and reprints its history) puts back once the reprint is in. Kept from the rest, read
    /// again at most every `scrolledAnchorRefresh` while output streams (`terminalDidChange`), and dropped at the
    /// bottom. Reading it never moves the viewport.
    private(set) var scrolledAnchor: GhosttyKeptScrollAnchor?
    /// When `scrolledAnchor` was last read.
    private var scrolledAnchorReadAt: ContinuousClock.Instant?
    /// A read of `scrolledAnchor` waits for the next main turn, out of the terminal change that asked for it.
    private var isScrolledAnchorRefreshScheduled = false
    static let scrolledAnchorRefresh: Duration = .seconds(2)

    /// A place a full clear of the pane is to put back: the kept place's rows, and when.
    private struct ClearedPlace {
        let anchor: GhosttyKeptScrollAnchor
        let clearedAt: ContinuousClock.Instant
        /// When the clear's hold ended and the place began to be put back under the frame.
        var placingSince: ContinuousClock.Instant?
    }

    /// The place the `clear` hold over the pane, or a `resize` hold that saw a clear, puts back when it ends
    /// (`beginRedrawSettleKeepingPlace`, `noteRedrawClear`).
    private var clearedPlace: ClearedPlace?
    /// The place being put back under the frame, its rows maybe still to come (`placeAfterClear`).
    private var placingPlace: ClearedPlace?
    /// A held place's search: how far it goes, and whether it looked away from where it started.
    var anchorSearch = AnchorSearch(screens: GhosttyManagedSurface.maxScreensSearched)
    /// How far a cleared place's search goes, in screens, nearest first.
    static let clearedPlaceSearchScreens = 40
    var onScrollStateChange: (() -> Void)?
    /// For the pane viewport: the viewport is about to go to the bottom, so a scroll the user still has in
    /// flight has to stop first instead of carrying it back up.
    var onScrollToBottom: (() -> Void)?
    /// For a clear's log line: the user's finger on the pane's scroll, read from the pane's viewport.
    var readFingerState: (() -> GhosttyFingerState)?
    /// For the screen's scroll to bottom button, apart from the pane viewport that owns `onScrollStateChange`.
    var onScrollPositionChange: (() -> Void)?
    /// Called on main each time the app has just moved Ghostty's viewport, a scroll's tell or a place put back, whether
    /// or not the state read back differs: tmux's clear wake for a pane scrolled up waits for the place to be told
    /// again after the clear moved the viewport to the bottom (`TmuxClearWakeHolds`).
    var onViewportTold: (() -> Void)?
    /// For the viewport: the user's input went to the pane, typed, from the toolbar or sent from the composer, so a
    /// wide window follows its cursor.
    var onInputSent: (() -> Void)?
    var isClearUnheard: () -> Bool = { false } // Its clear fed, unheard: half drawn (`noteClearCaughtUp`).
    var onLocalSelectionGeometryChange: (() -> Void)?
    var onRendererRecoveryChange: (() -> Void)?
    /// The pane's last good frame, held over its terminal while a full redraw settles (`GhosttyRedrawSettle`).
    private(set) var redrawSettleFrame: CGImage?
    /// Whose frame `redrawSettleFrame` is, for the hold's log.
    private var redrawSettleHeldFrame = GhosttyRedrawSettle.HeldFrame.current
    /// How far above the scroll window's top another pane showed the top of `redrawSettleFrame`, its whole surface,
    /// in points without its slide (`GhosttyPaneScrollContainerView.surfaceRise`): a switch's `leaving` frame sits
    /// there, where that pane's rows were, rather than at this pane's own travel, frozen under the hold. Nil places the
    /// frame where this pane's surface sits.
    private(set) var redrawSettleFrameRise: CGFloat?
    /// The held frame was taken or let go.
    var onRedrawSettleChange: (() -> Void)?
    /// Whether the held frame last let go is cut away rather than crossfaded (`GhosttyRedrawSettle.Summary.cutsAway`):
    /// a held place's search placed the viewport, or input ended a search's hold, and a crossfade would show two
    /// positions over each other.
    private(set) var redrawSettleEndsWithCut = false
    /// How long the frame of the hold that just ended fades out (`GhosttyRedrawSettle.Summary.releaseFade`).
    private(set) var redrawSettleReleaseFade = GhosttyRedrawSettle.releaseFade
    /// A hold ended, for its log.
    var onRedrawSettled: ((GhosttyRedrawSettle.Summary) -> Void)?
    /// The scroll route changed (`GhosttySurfaceScrollRoute`): the pane went to or left its alternate screen, or
    /// its program took or let go of the mouse.
    var onScrollRouteChange: ((GhosttySurfaceScrollRoute) -> Void)?
    var redrawSettle = GhosttyRedrawSettle()
    private var redrawSettleTimer: DispatchWorkItem?
    /// The hold's next terminal change is the pane taking tmux's new size (`beginRedrawSettleForTmuxSize`).
    private var awaitsResizeChange = false
    /// That change is the pane taking tmux's size for a switch to a pane whose program won't reprint: the switch's
    /// hold ends soon after it (`GhosttyRedrawSettle.noteSwitchSize`).
    private var resizeChangeEndsSwitch = false
    /// When tmux last gave the pane a new size while it wasn't on screen, and its program hasn't been heard from
    /// since (`noteTmuxSizeOffScreen`): a switch to the pane right after waits for its reprint.
    private var offScreenResizeAt: ContinuousClock.Instant?
    /// Whether a size tmux gave the pane off screen since then changed its width.
    private var offScreenResizeChangedWidth = false
    /// Whether the last size tmux gave the pane changed its width.
    private var tmuxSizeChangedWidth = false
    /// Whether the current hold is over a new width: the size it began over, or one that came during it. Only such a
    /// hold tells whether the program reprints for a size, as Claude Code draws nothing for a new height alone
    /// (`GhosttySwitchReprintPolicy.noteHoldEnded`).
    private var redrawHoldChangedWidth = false
    /// When a switch to the pane began its hold before tmux's size for the switch reached the pane: the next size,
    /// within `burstCap`, is that one (a zoomed window's hidden pane widened), which a slow link brings after the
    /// switch's hold has ended (`beginRedrawSettleForTmuxSize`).
    private var switchedAt: ContinuousClock.Instant?
    /// When tmux paused the pane's output, until it continues it (`noteOutputPaused`); nil when it isn't paused.
    private var outputPausedAt: ContinuousClock.Instant?
    /// tmux's size for the pane, in cells, as its terminal has it (`TerminalPaneRenderer.noteTmuxSize`); nil until
    /// tmux gave one.
    var tmuxCells: (columns: UInt32, rows: UInt32)? {
        didSet {
            tmuxSizeChangedWidth = oldValue != nil && oldValue?.columns != tmuxCells?.columns
            keepAlternateFrameBeforeResize(from: oldValue)
        }
    }

    /// Whether a switch to the pane waits for its program's reprint at the size tmux gives it for the switch.
    private(set) var switchReprint = GhosttySwitchReprintPolicy()
    /// The pane's foreground program, as tmux names it: a shell's switches don't wait for a reprint, and a new
    /// program forgets whether the old one reprinted (`GhosttySwitchReprintPolicy`).
    var foregroundProgram: String? {
        get { switchReprint.program }
        set { switchReprint.noteProgram(newValue) }
    }
    /// For Instruments: each redraw hold, from its frame taken to its release, next to Ghostty's frame signposts.
    private static let signposter = OSSignposter(subsystem: "io.github.brock8503.voicemux", category: .pointsOfInterest)
    private var redrawHoldSignpost: OSSignpostIntervalState?
    #if DEBUG
    /// For the redraw tests: where the top row the user was reading went across a full clear.
    private var redrawPosition = GhosttyRedrawPositionProbe()
    /// The probe's rows are read on the next main turn, not inside the scroll state's change.
    private var isRedrawPositionCaptureScheduled = false
    /// For the reconnect tests (`terminal.pane.rows`): how many times this surface set its terminal's viewport,
    /// a search's looks included. A look shows for a frame, too short for a screenshot, so the tests count them.
    private(set) var viewportOffsetSetsForTesting = 0
    /// How many of those were made with no frame held over the pane: a user's scroll, or a move that reached the screen.
    private(set) var unheldViewportOffsetSetsForTesting = 0
    /// Every move of Ghostty's viewport the app made, for the scroll soak's probe.
    private(set) var viewportSetsForTesting = 0
    /// For the unit tests: called as this surface sets its terminal's viewport, before it does.
    var onViewportSetForTesting: (() -> Void)?
    #endif

    init(
        id: UUID,
        view: GhosttyKitSurfaceView,
        controlSurface: GhosttyKitControlSurface,
        inputSink: any TerminalPaneInputSink,
        interactionState: GhosttySurfaceInteractionState
    ) {
        self.id = id
        self.view = view
        self.controlSurface = controlSurface
        self.inputSink = inputSink
        scrollState = interactionState.scrollState
        scrollRoute = interactionState.scrollRoute
    }

    func applyTerminalTheme(_ theme: TerminalTheme) {
        view.applyTerminalTheme(theme)
    }

    // MARK: Pictures that never arrived

    /// The tmux pane this surface shows, for its log lines (`TmuxPaneSurface` sets it).
    var logPaneID: UInt64?
    /// Puts back pictures the pane shows placeholders for from the phone's own copy (`TmuxPaneSurface` sets it):
    /// given the ids newly found missing, it calls back with those it has no copy of, which are then logged.
    var restoreMissingImages: ((Set<UInt32>, @escaping @MainActor @Sendable (Set<UInt32>) -> Void) -> Void)?
    private var isMissingImageCheckScheduled = false
    /// Which missing pictures to ask the phone's copy for, so each is asked for and logged once while it stays on
    /// screen, unless the copy put back was lost.
    private var missingImageRestores = GhosttyMissingImageRestores()
    /// Counts the terminals this surface showed: a restore asked of an old one says nothing of the new one's.
    private var missingImageGeneration = 0

    /// Looks, a little after the pane's terminal changed (coalesced, so a flood of output reads once), for kitty
    /// placeholders on screen whose picture isn't stored (tmux paused the pane during the upload), and logs each.
    /// Nothing is drawn for them: the cells stay blank, as they would with no picture.
    private func scheduleMissingImageCheck() {
        guard !isMissingImageCheckScheduled else { return }
        isMissingImageCheckScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            isMissingImageCheckScheduled = false
            checkMissingImages()
        }
    }

    private func checkMissingImages() {
        guard rendererIsAvailable, let images = controlSurface.missingImages() else { return }
        let check = missingImageRestores.check(missing: Set(images.map(\.imageID)))
        logImagesNotReceived(check.givenUp, reason: "restore_not_shown")
        for id in check.lost.sorted() {
            VoiceMuxLog.info(.terminal, "kittyImage.restoreLost", [
                "image": Int(id), "pane": logPaneID.map(String.init) ?? "none",
            ])
        }
        guard !check.restore.isEmpty else { return }
        guard let restoreMissingImages else { return logImagesNotReceived(check.restore) }
        let asked = check.restore, generation = missingImageGeneration
        restoreMissingImages(asked) { [weak self] unrestored in
            guard let self else { return }
            logImagesNotReceived(unrestored)
            guard generation == missingImageGeneration else { return }
            missingImageRestores.restoreFinished(asked: asked, unrestored: unrestored)
            // Look again once the copies are in: dropped unseen, they are asked for again.
            if unrestored != asked { scheduleMissingImageCheck() }
        }
    }

    private func logImagesNotReceived(_ ids: Set<UInt32>, reason: String = "placeholders_without_image") {
        for id in ids.sorted() {
            VoiceMuxLog.warning(.terminal, "kittyImage.notReceived", [
                "reason": reason,
                "image": Int(id),
                "pane": logPaneID.map(String.init) ?? "none",
            ])
        }
    }

    @discardableResult
    func sendInput(_ text: String) -> FocusedTerminalInputSubmissionResult {
        guard !text.isEmpty else { return .empty }
        guard rendererIsAvailable else { return .surfaceRejected }
        guard controlSurface.sendInput(text) else { return .surfaceRejected }
        noteSentInput()
        onLocalSelectionGeometryChange?()
        return .accepted
    }

    func sendPasteAwaitingCommandCompletion(_ text: String) async -> Bool {
        guard !text.isEmpty, rendererIsAvailable, let inputSink else { return false }
        noteSentInput()
        return await inputSink.sendPasteAwaitingCommandCompletion(text)
    }

    @discardableResult
    func sendKeyEvent(_ event: GhosttySurfaceKeyEvent) -> FocusedTerminalInputSubmissionResult {
        guard rendererIsAvailable else { return .surfaceRejected }
        guard TerminalNamedKey.route(event, inputSink, controlSurface.sendKeyEvent) else { return .surfaceRejected }
        noteSentInput()
        onLocalSelectionGeometryChange?()
        return .accepted
    }

    func sendKeyEventAwaitingCommandCompletion(_ event: GhosttySurfaceKeyEvent) async -> Bool {
        guard rendererIsAvailable, let inputSink else { return false }
        noteSentInput()
        let delivered = await inputSink.sendKeyEventAwaitingCommandCompletion(event)
        if delivered {
            onLocalSelectionGeometryChange?()
        }
        return delivered
    }

    /// Draws an input method's unfinished text over the cursor, nil to clear it. Like typing,
    /// composing ends the selection.
    func setPreedit(_ text: String?) {
        if text != nil { endSelection() }
        controlSurface.setPreedit(text)
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible {
            frameAsHidden = nil
            alternateFrameAsHidden = nil
        }
        _ = controlSurface.setVisible(visible)
    }

    /// The frame the pane showed as it was hidden, given as its frame while it stays hidden (`currentFrame`): Ghostty
    /// releases a hidden surface's swap chain, whose released buffer the layer goes on showing, so a switch's hold
    /// reading it after a hide that tmux's topology brought first read zeros, a black pane. Kept a second at most.
    private(set) var frameAsHidden: CGImage?
    private static let frameAsHiddenLifetime: TimeInterval = 1

    /// The frame a pane on its alternate screen showed as it hid, and its size in cells then: its full-screen
    /// program's own screen, which a switch back to the pane holds while the program reprints, rather than the
    /// leaving pane's (`keptFrame(toShowAt:)`). Kept until the pane shows again or leaves its alternate screen, or
    /// a memory warning (`dropKeptFrames`).
    private var alternateFrameAsHidden: (image: CGImage, columns: UInt32, rows: UInt32)?

    /// The frame the pane kept as it hid on its alternate screen, when it was drawn at the size a switch shows the
    /// pane at, `frame`: nil otherwise, so a held frame is never stretched.
    func keptFrame(toShowAt frame: GhosttyTerminalGridRect) -> CGImage? {
        guard let kept = alternateFrameAsHidden, isOnAlternateScreen,
              kept.columns == frame.columns, kept.rows == frame.rows
        else { return nil }
        return kept.image
    }

    /// Lets go of the frames kept for a switch back to the pane, as memory runs short.
    func dropKeptFrames() {
        alternateFrameAsHidden = nil
        alternateFrameBeforeResize = nil
    }

    /// The frame a shown pane on its alternate screen had at its size before tmux's last resize, and when: tmux
    /// gives the pane a switch leaves its split size before the switch hides it, and its terminal takes that size
    /// right after (`TmuxTerminalSession.applyCurrentPresentationConfiguration`), so the frame the pane shows as it
    /// hides may already be drawn at the split size. The one before the resize is the pane's screen at the size a
    /// switch back shows it at.
    private var alternateFrameBeforeResize: (image: CGImage, columns: UInt32, rows: UInt32, at: ContinuousClock.Instant)?

    private func keepAlternateFrameBeforeResize(from previous: (columns: UInt32, rows: UInt32)?) {
        guard isVisible, isOnAlternateScreen, let previous, let tmuxCells,
              previous.columns != tmuxCells.columns || previous.rows != tmuxCells.rows,
              let image = readLayerFrame(logsFailure: false)
        else { return }
        alternateFrameBeforeResize = (image, previous.columns, previous.rows, .now)
    }

    /// The pane is about to be hidden: keeps the frame it shows now, while its swap chain is still its own. A pane
    /// that drew no rows yet keeps none, as a resize holds none over it (`resizeHoldFrame`).
    func keepFrameAsItHides() {
        guard isVisible else { return }
        frameAsHidden = try? drawnLayerFrame()?.image()
        guard let kept = frameAsHidden else { return }
        // In tmux's cells, as a switch compares them (`switchHolds`): the frame from before a resize the switch
        // that hides the pane just brought, if any, else the one it shows.
        if isOnAlternateScreen {
            if let before = alternateFrameBeforeResize, .now - before.at < .seconds(1) {
                alternateFrameAsHidden = (before.image, before.columns, before.rows)
            } else if let tmuxCells {
                alternateFrameAsHidden = (kept, tmuxCells.columns, tmuxCells.rows)
            }
        }
        alternateFrameBeforeResize = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.frameAsHiddenLifetime) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.frameAsHidden === kept else { return }
                self.frameAsHidden = nil
            }
        }
    }

    func setFocused(_ focused: Bool) {
        guard focused != isFocused else { return }
        isFocused = focused
        _ = controlSurface.setFocused(focused)
    }

    func prepareForPermanentRemoval() {
        onScrollRouteChange = nil
        onScrollStateChange = nil
        onScrollToBottom = nil
        readFingerState = nil
        onScrollPositionChange = nil
        onInputSent = nil
        setFocused(false)
        setVisible(false)
        view.isHidden = true
        view.removeFromSuperview()
        onLocalSelectionGeometryChange?()
        onLocalSelectionGeometryChange = nil
        onRendererRecoveryChange = nil
        redrawSettleTimer?.cancel()
        redrawSettleTimer = nil
        redrawSettle = GhosttyRedrawSettle()
        redrawSettleFrame = nil
        redrawSettleFrameRise = nil
        onRedrawSettleChange = nil
        onRedrawSettled = nil
        endRedrawHoldSignpost("ended=removed")
    }

    func replaceControlSurface(_ replacement: GhosttyKitControlSurface) {
        controlSurface = replacement
        refreshInteractionState()
        isFocused = false
        isVisible = false
        // The pictures logged were the old terminal's: look again at the new one.
        missingImageRestores = GhosttyMissingImageRestores()
        missingImageGeneration += 1
        scheduleMissingImageCheck()
    }

    func beginRendererRecovery(snapshot: CGImage?) {
        rendererIsAvailable = false
        if let snapshot {
            rendererRecoverySnapshot = snapshot
        }
        onRendererRecoveryChange?()
    }

    func finishRendererReplacement(isAvailable: Bool) {
        rendererIsAvailable = isAvailable
        if isAvailable {
            rendererRecoverySnapshot = nil
            // A check while the renderer was away read nothing. A pane that came back quiet (a reconnect recaptures
            // it before its first frame) sends no change after this to look again.
            scheduleMissingImageCheck()
        }
        onRendererRecoveryChange?()
    }

    /// Reads the scroll state after the pane's terminal changed. tmux rehydrating the pane (after a resize
    /// its terminal couldn't follow, say) erases and replays the history, which sends a viewport the user
    /// had scrolled up to the bottom; it opens again the same rows above the bottom. Input sent since the
    /// last change, or a scroll, which updates the state as it happens, leaves the new position alone.
    func terminalDidChange() {
        // Last, at the scroll position this change ends at.
        defer { scheduleMissingImageCheck() }
        if redrawSettle.isHolding {
            // The pane's own resize isn't the reprint (`beginRedrawSettleForTmuxSize`).
            if awaitsResizeChange {
                awaitsResizeChange = false
                if resizeChangeEndsSwitch {
                    resizeChangeEndsSwitch = false
                    redrawSettle.noteSwitchSize(at: .now)
                }
            } else {
                redrawSettle.noteOutput(at: .now)
            }
            scheduleRedrawSettle()
        }
        // Inside the program's synchronized update nothing is laid out by: its close reads the change.
        if redrawSettle.isUpdateOpen(at: .now) { return }
        let before = followedScrollPosition
        let sentInput = sentInputSinceTerminalChange
        sentInputSinceTerminalChange = false
        refreshInteractionState()
        noteOutputForScrolledAnchor()
        if followHeldAnchor(sentInput: sentInput) {
            awaitClearedPlace()
            return
        }
        guard !sentInput, scrollRoute == .viewport,
              case .rowsAboveBottom = before,
              followedScrollPosition == .bottom
        else { return }
        restore(before)
    }

    /// Input went to the pane: its next change follows what was typed, and a held frame gives way at once. Typing
    /// takes the pane to its bottom, so the scrolled place goes.
    private func noteSentInput() {
        sentInputSinceTerminalChange = true
        scrolledAnchor = nil
        // Ghostty takes its viewport to its bottom on input; a rest at that bottom, in the tall grid's region or the
        // slide's room, follows it there too.
        setGridRest(nil)
        onInputSent?()
        guard redrawSettle.isHolding, let summary = redrawSettle.noteInput(at: .now) else { return }
        finishRedrawSettle(summary)
    }

    // MARK: Redraw settle

    /// Whether a held frame covers the terminal.
    var isHoldingRedraw: Bool { redrawSettle.isHolding }

    /// What the held frame is held for; nil when none is.
    var redrawHoldCause: GhosttyRedrawSettle.Cause? { redrawSettle.holdCause }

    /// When the current redraw hold began; nil when none is held.
    var redrawHoldStart: ContinuousClock.Instant? { redrawSettle.holdStart }

    /// The frame the pane shows now; nil, logged, when it can't be read.
    func currentFrame() -> CGImage? {
        if !isVisible, let frameAsHidden { return frameAsHidden }
        return readLayerFrame(logsFailure: true)
    }

    private func readLayerFrame(logsFailure: Bool) -> CGImage? {
        guard let layer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer) else {
            if logsFailure {
                VoiceMuxLog.warning(.terminal, "redraw.holdFailed", ["surface": ghosttyDiagnosticShortID(id), "reason": "no_renderer_layer"])
            }
            return nil
        }
        do {
            return try GhosttyIOSurfaceFrame.read(from: layer).image()
        } catch {
            guard logsFailure else { return nil }
            VoiceMuxLog.warning(
                .terminal, "redraw.holdFailed",
                ["surface": ghosttyDiagnosticShortID(id), "reason": "frame_unreadable"],
                error: error
            )
            return nil
        }
    }

    /// Something that can rewrite the pane's history in place happened (a clear, tmux's new size for the pane, a pause
    /// that the pane's recapture follows): a held place searches again even with its offset and history length as
    /// they were (`GhosttyHeldAnchorPolicy.historyRewritten`).
    func noteHistoryRewritten() {
        heldAnchor?.historyRewritten(at: .now)
    }

    /// Holds `frame` over the terminal while the redraw a resize starts settles. A resize during a hold keeps
    /// the frame held and waits for quiet again; `frame` is read only when a hold starts. `now` is when the
    /// resize happened, so a hold started for a client size sent counts from that send.
    /// A `paneSwitch` hold over a pane tmux resized off screen just before waits for its reprint
    /// (`noteTmuxSizeOffScreen`), and so does one over a pane tmux `widens` for the switch but hasn't yet: the app
    /// shows the pane at once, and over a slow link tmux's size for it comes a round trip later, its reprint after.
    func beginRedrawSettle(
        _ cause: GhosttyRedrawSettle.Cause,
        isSceneActive: Bool = true,
        at now: ContinuousClock.Instant = .now,
        awaitsLayout: Bool = false,
        heldFrame: GhosttyRedrawSettle.HeldFrame = .current,
        heldFrameRise: CGFloat? = nil,
        widens: Bool = false,
        frame: () -> CGImage?
    ) {
        guard isSceneActive else { return }
        let resizedForSwitch = offScreenResizeAt.map { now - $0 < GhosttyRedrawSettle.switchOutputWait } == true
        let awaitsSize = cause == .paneSwitch && widens && !resizedForSwitch
        let awaitsReprint = cause == .paneSwitch && (resizedForSwitch || awaitsSize)
            && switchReprint.awaitsReprint(isOnAlternateScreen: isOnAlternateScreen)
        let changedWidth = resizedForSwitch && offScreenResizeChangedWidth
        if cause == .paneSwitch {
            offScreenResizeAt = nil
            offScreenResizeChangedWidth = false
            switchedAt = resizedForSwitch ? nil : now
        }
        if !redrawSettle.isHolding {
            guard let frame = frame() else { return }
            redrawHoldChangedWidth = cause == .paneSwitch && changedWidth
            awaitsResizeChange = false
            resizeChangeEndsSwitch = false
            redrawSettleFrame = frame
            redrawSettleHeldFrame = heldFrame
            redrawSettleFrameRise = heldFrameRise
            // The tall grid's travel and rest place the held frame: they stay until it goes (`thawGridScroll`).
            gridScroll.freeze()
            onRedrawSettleChange?()
            redrawHoldSignpost = Self.signposter.beginInterval(
                "Redraw hold", id: Self.signposter.makeSignpostID(), "cause=\(cause.rawValue, privacy: .public)"
            )
        }
        redrawSettle.begin(
            cause, at: now, isSceneActive: isSceneActive, awaitsLayout: awaitsLayout, awaitsReprint: awaitsReprint,
            awaitsSize: awaitsSize
        )
        // tmux paused the pane before the switch's hold began, and is yet to continue it. A pause older than `cap`
        // whose continue never reached us doesn't hold the switch.
        if cause == .paneSwitch, let outputPausedAt, now - outputPausedAt < GhosttyRedrawSettle.cap {
            redrawSettle.noteOutputPaused()
        }
        // The pane's terminal takes the size tmux gave it off screen next, unless it already has: the switch's hold
        // over a pane that won't reprint ends soon after.
        if cause == .paneSwitch, resizedForSwitch, !awaitsReprint, redrawSettle.holdCause == .paneSwitch {
            awaitsResizeChange = true
            resizeChangeEndsSwitch = true
        }
        scheduleRedrawSettle()
    }

    /// tmux gave the pane a new size while it wasn't on screen, so held nothing: a hidden pane of a zoomed window,
    /// which a switch to it resizes to the window just before the pane shows. Its program redraws for the size only
    /// later, so a switch's hold over it soon after waits for that (`beginRedrawSettle`), unless the program's output
    /// came first.
    func noteTmuxSizeOffScreen(at now: ContinuousClock.Instant = .now) {
        offScreenResizeChangedWidth = (offScreenResizeAt != nil && offScreenResizeChangedWidth) || tmuxSizeChangedWidth
        offScreenResizeAt = now
    }

    /// tmux paused the pane's output: the client recaptures the pane, and until tmux continues it, its screen is the one
    /// from before the pause. A switch's hold over it, now or within `cap`, lasts until the continue
    /// (`GhosttyRedrawSettle.noteOutputPaused`).
    func noteOutputPaused(at now: ContinuousClock.Instant = .now) {
        outputPausedAt = now
        guard redrawSettle.noteOutputPaused() else { return }
        scheduleRedrawSettle()
    }

    /// tmux continued the pane, and its recapture is in: a switch's hold waiting for it ends soon after
    /// (`GhosttyRedrawSettle.noteOutputResumed`).
    func noteOutputResumed() {
        outputPausedAt = nil
        guard redrawSettle.noteOutputResumed(at: .now) else { return }
        scheduleRedrawSettle()
    }

    /// The pane's program sent output after a switch to the pane (`TmuxSwitchOutputScanner`): a switch's hold waiting
    /// for its reprint counts the pane's changes from here, and a switch's hold yet to come doesn't wait.
    func noteProgramOutput() {
        guard redrawSettle.isHolding else {
            offScreenResizeAt = nil
            return
        }
        redrawSettle.noteProgramOutput(at: .now)
        scheduleRedrawSettle()
    }

    /// The pane's full-screen program cleared its alternate screen: a switch's hold waiting for its reprint ends once
    /// the repaint that follows is drawn (`GhosttyRedrawSettle.noteFullScreenClear`).
    func noteFullScreenClear() {
        guard redrawSettle.noteFullScreenClear(at: .now) else { return }
        scheduleRedrawSettle()
    }

    /// The full-screen program's repaint reached the pane's bottom: the hold over it ends once its output pauses
    /// (`GhosttyRedrawSettle.noteFullScreenRepaintDrawn`).
    func noteFullScreenRepaintDrawn() {
        guard redrawSettle.noteFullScreenRepaintDrawn(at: .now) else { return }
        scheduleRedrawSettle()
    }

    /// The pane's output cleared its screen during a hold: its reprint begins (`GhosttyRedrawSettle.noteClear`). A
    /// resize's hold over a pane scrolled up to a kept place puts that place back once it ends, as a clear's own hold
    /// does (`beginRedrawSettleKeepingPlace`): the clear wipes the history, and the reprint, wrapped at the new width,
    /// is searched for the place's rows under the frame (`placeAfterClear`). A held place's searches stop.
    func noteRedrawClear() {
        redrawSettle.noteClear()
        guard redrawSettle.holdCause == .resize, clearedPlace == nil, placingPlace == nil,
              let anchor = scrolledAnchor, scrollRoute == .viewport,
              case .rowsAboveBottom = followedScrollPosition
        else { return }
        releaseHeldAnchor(reason: "cleared")
        clearedPlace = ClearedPlace(anchor: anchor, clearedAt: .now)
    }

    /// The program ended a synchronized update in the pane's output: a hold over its reprint ends soon after
    /// (`GhosttyRedrawSettle.noteSynchronizedUpdateEnded`). True when it does.
    @discardableResult
    func noteSynchronizedUpdateEnded() -> Bool {
        guard redrawSettle.noteSynchronizedUpdateEnded(at: .now) else { return false }
        scheduleRedrawSettle()
        return true
    }

    /// tmux's new size for the pane, before the surface's terminal takes it. A hold that waits for the reprint
    /// (one the client size sent started, say) goes back to waiting for it (`GhosttyRedrawSettle.rearm`); any other
    /// hold goes on as a resize during it would; with none held, a `resize` hold starts with `frame`.
    ///
    /// The terminal takes the size on the controller's queue, which reports it as a change of the pane after the
    /// topology that brought the size here. That change is the pane's own resize, not the program's reprint, so
    /// the next change a hold here sees isn't counted as output.
    ///
    /// The size a switch brought, to a pane whose program won't reprint for it, holds nothing more: Ghostty rewraps
    /// the rows itself, and a hold would only wait for a reprint that never comes.
    func beginRedrawSettleForTmuxSize(isSceneActive: Bool = true, frame: () -> CGImage?) {
        guard isSceneActive else { return }
        let now = ContinuousClock.now
        let isSwitchSize = switchedAt.map { now - $0 < GhosttyRedrawSettle.burstCap } == true
        switchedAt = nil
        let switchAwaitsReprint = switchReprint.awaitsReprint(isOnAlternateScreen: isOnAlternateScreen)
        if isSwitchSize, !switchAwaitsReprint, !redrawSettle.isHolding || redrawSettle.holdCause == .paneSwitch {
            if redrawSettle.holdCause == .paneSwitch {
                awaitsResizeChange = true
                resizeChangeEndsSwitch = true
            }
            return
        }
        if redrawSettle.isHolding, redrawSettle.rearm(at: now, switchAwaitsReprint: switchAwaitsReprint) {
            awaitsResizeChange = true
            if tmuxSizeChangedWidth { redrawHoldChangedWidth = true }
            scheduleRedrawSettle()
            return
        }
        let wasHolding = redrawSettle.isHolding
        beginRedrawSettle(.resize, isSceneActive: isSceneActive, frame: frame)
        if !wasHolding, redrawSettle.isHolding { awaitsResizeChange = true }
        if redrawSettle.isHolding, tmuxSizeChangedWidth { redrawHoldChangedWidth = true }
    }

    /// The fork's render hold over the pane timed out, and what it kept back draws from now: a hold that waits for
    /// the reprint waits for the rest of the program's update (`GhosttyRedrawSettle.renderHoldTimedOut`). False when
    /// no hold here could.
    @discardableResult
    func extendRedrawSettleForRenderHoldTimeout(blockBegan: ContinuousClock.Instant) -> Bool {
        guard redrawSettle.renderHoldTimedOut(at: .now, blockBegan: blockBegan) else { return false }
        awaitsResizeChange = false
        scheduleRedrawSettle()
        return true
    }

    func awaitSwitchFirstRows() { redrawSettle.awaitFirstRows() }

    /// The arriving pane drew its first rows: the pane left's frame gives way to them.
    func endRedrawSettleForFirstRows() {
        guard let summary = redrawSettle.endForFirstRows(at: .now) else { return }
        finishRedrawSettle(summary)
    }

    /// The app left the foreground: a held frame gives way now, as the suspended app couldn't run the cap.
    func endRedrawSettleForInactiveScene() {
        guard let summary = redrawSettle.endForInactiveScene(at: .now) else { return }
        finishRedrawSettle(summary)
    }

    func scheduleRedrawSettle() {
        redrawSettleTimer?.cancel()
        guard let deadline = redrawSettle.deadline else {
            redrawSettleTimer = nil
            return
        }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.expireRedrawSettle() }
        }
        redrawSettleTimer = item
        let delay = ContinuousClock.now.duration(to: deadline)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .nanoseconds(Int(max(0, delay / .nanoseconds(1)))),
            execute: item
        )
    }

    private func expireRedrawSettle() {
        let now = ContinuousClock.now
        // Nothing ends on a half-drawn pane: its clear unheard (`noteClearCaughtUp`), or inside the program's update.
        if isClearUnheard() { return }
        if redrawSettle.isUpdateOpen(at: now) { return scheduleRedrawSettle() }
        if redrawSettle.closeOverdueUpdate(at: now) { terminalDidChange() }
        if placingPlace != nil, let placeBy = redrawSettle.placeDeadline, now >= placeBy {
            giveUpClearedPlace(at: now)
            scheduleRedrawSettle()
            return
        }
        guard let summary = redrawSettle.expire(at: now) else {
            scheduleRedrawSettle()
            return
        }
        finishRedrawSettle(summary)
    }

    private func finishRedrawSettle(_ summary: GhosttyRedrawSettle.Summary) {
        let isUsers = summary.ending == .input || summary.ending == .inactive
        if let place = clearedPlace {
            clearedPlace = nil
            if summary.cause == .clear || summary.cause == .resize, !isUsers {
                placeAfterClear(place, after: summary)
                return
            }
        }
        if placingPlace != nil {
            // Input, or the app leaving the foreground: the place isn't put back.
            placingPlace = nil
            releaseHeldAnchor(reason: summary.ending.rawValue)
        }
        awaitsResizeChange = false
        resizeChangeEndsSwitch = false
        redrawSettleTimer?.cancel()
        redrawSettleTimer = nil
        redrawSettleEndsWithCut = summary.cutsAway
        redrawSettleReleaseFade = summary.releaseFade
        redrawSettleFrame = nil
        redrawSettleFrameRise = nil
        onRedrawSettleChange?()
        thawGridScroll()
        switchReprint.noteHoldEnded(summary, changedWidth: redrawHoldChangedWidth)
        redrawHoldChangedWidth = false
        onRedrawSettled?(summary.showing(redrawSettleHeldFrame))
        endRedrawHoldSignpost("ended=\(summary.ending.rawValue) outputs=\(summary.outputs)")
    }

    private func endRedrawHoldSignpost(_ outcome: String) {
        guard let state = redrawHoldSignpost else { return }
        redrawHoldSignpost = nil
        Self.signposter.endInterval("Redraw hold", state, "\(outcome, privacy: .public)")
    }

    func refreshInteractionState() {
        let state = controlSurface.interactionState()
        let changed = state.scrollState != scrollState || state.scrollRoute != scrollRoute
        let routeChanged = state.scrollRoute != scrollRoute
        if routeChanged {
            // Another screen (the alternate one) or a mouse mode: the bottom is followed again.
            gridScroll.reset()
        } else if shownFrameScroll == nil, scrollState.offset >= scrollState.maxRow,
                  state.scrollState.offset >= state.scrollState.maxRow, state.scrollState.maxRow > scrollState.maxRow {
            // Rows went into the history from the grid's top: a rest in the grid goes up with what it showed, with
            // the frame that shows them. A kit whose frames carry their scroll state moves it with the frame alone
            // (`rendererShowedFrame(scroll:)`); this one's frames don't say which of them shows the rows.
            let generation = gridScroll.historyGrewBeforeFrame(byRows: state.scrollState.maxRow - scrollState.maxRow)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.historyFrameFallback) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.gridScroll.fallbackElapsed(generation: generation) else { return }
                    self.showGridRestMoved("fallback")
                }
            }
        }
        scrollState = state.scrollState
        scrollRoute = state.scrollRoute
        if routeChanged { onScrollRouteChange?(scrollRoute) }
        if changed {
            onScrollStateChange?()
            onScrollPositionChange?()
        }
        onLocalSelectionGeometryChange?()
    }

    // MARK: Selection

    func selectWord(at point: CGPoint) -> GhosttyLocalSelectionOutcome {
        controlSurface.selectWord(at: point)
    }

    /// A link that doesn't match leaves the selection as it was. A path Ghostty's pattern ran on into a shell
    /// operator after it (`~/Development/scratch &&`) is selected up to the path's end
    /// (`TerminalPreviewTapTarget.linkTextBeforeShellOperator`), so neither the highlight nor what it previews
    /// takes the operator.
    func selectLink(at point: CGPoint) -> GhosttyLocalLinkSelectionOutcome {
        let outcome = controlSurface.selectLink(at: point)
        guard case .match(let snapshot, nil) = outcome,
              let start = snapshot.start.flatMap(controlSurface.viewportCell(of:)),
              let text = controlSurface.readSelection()
        else { return outcome }
        let link = TerminalPreviewTapTarget.linkTextBeforeShellOperator(text)
        let columns = Int(controlSurface.viewportSize.columns)
        guard !link.isEmpty, link.count < text.count, columns > 0 else { return outcome }
        let last = Int(start.column) + link.reduce(0) { $0 + TerminalPreviewTapTarget.cellWidth(of: $1) } - 1
        guard let frame = controlSurface.viewportFrame(
                  row: Int(start.row) + last / columns, columns: (last % columns)...(last % columns)
              ),
              case .snapshot(let trimmed) = setSelectionEndpoint(
                  GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_END, at: CGPoint(x: frame.midX, y: frame.midY)
              )
        else {
            VoiceMuxLog.error(.terminal, "selection.linkTrimFailed", ["surface": ghosttyDiagnosticShortID(id)])
            return outcome
        }
        return .match(snapshot: trimmed, explicitTarget: nil)
    }

    /// The file path or local address printed under the point, in the view's points, that a tap previews.
    /// Ghostty finds the link or word there as a long press would, and the selection that takes is cleared
    /// again before the screen draws; the caller taps only when nothing is selected.
    /// What a press at `point` is on: a path or address, with every cell it takes over the rows it wraps onto.
    /// Found with Ghostty's own hit test (a link, else a word), whose selection is cleared at once.
    func tapTarget(at point: CGPoint) -> TerminalTapTarget? {
        guard rendererIsAvailable else { return nil }
        let text: String?
        let selection: GhosttyLocalSelectionSnapshot
        var explicitTarget: String?
        switch selectLink(at: point) {
        case .match(let snapshot, let target):
            text = controlSurface.readSelection()
            selection = snapshot
            explicitTarget = target
        case .noMatch:
            guard case .snapshot(let snapshot) = controlSurface.selectWord(at: point), snapshot.isActive else {
                return nil
            }
            text = controlSurface.readSelection()
            selection = snapshot
        case .unavailable:
            return nil
        }
        _ = controlSurface.clearSelection()
        guard let text, !text.isEmpty else { return nil }
        // A program that wraps its own lines (Ink does) leaves no wrap flag for Ghostty to follow, so a path or
        // address it broke across rows is joined from the screen's text.
        return TerminalTapTarget.resolve(
            word: text,
            explicitTarget: explicitTarget,
            from: selection.start.flatMap(previewTapCell(of:)),
            to: selection.end.flatMap(previewTapCell(of:)),
            rows: explicitTarget == nil
                ? controlSurface.readViewportRows().map {
                    TerminalTapTarget.viewRows($0, topOverscanRows: Int(controlSurface.topOverscanRows))
                }
                : nil,
            columns: Int(controlSurface.viewportSize.columns)
        )
    }

    /// Selects every cell `target` takes, from its first to its last, over the rows it wraps onto.
    func selectWhole(_ target: TerminalTapTarget) -> GhosttyLocalSelectionOutcome {
        guard let span = target.span,
              let first = controlSurface.viewportFrame(row: span.start.row, columns: span.start.column...span.start.column),
              let last = controlSurface.viewportFrame(row: span.end.row, columns: span.end.column...span.end.column)
        else { return .unavailable }
        let start = CGPoint(x: first.midX, y: first.midY)
        guard case .snapshot = selectWord(at: start) else { return .unavailable }
        _ = setSelectionEndpoint(GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_START, at: start)
        return setSelectionEndpoint(GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_END, at: CGPoint(x: last.midX, y: last.midY))
    }

    /// The frames of the cells `target` takes, a frame for each row, in the view's points.
    func frames(of target: TerminalTapTarget) -> [CGRect] {
        target.segments.compactMap { controlSurface.viewportFrame(row: $0.row, columns: $0.columns) }
    }

    private func previewTapCell(of frame: CGRect) -> TerminalPreviewTapTarget.Cell? {
        controlSurface.viewportCell(of: frame).map {
            TerminalPreviewTapTarget.Cell(row: Int(clamping: $0.row), column: Int($0.column))
        }
    }

    /// The inline image under the point, in the view's points.
    func image(at point: CGPoint) -> GhosttyTerminalImage? {
        controlSurface.image(at: point)
    }

    func setSelectionEndpoint(
        _ endpoint: ghostty_terminal_surface_selection_endpoint_e,
        at point: CGPoint
    ) -> GhosttyLocalSelectionOutcome {
        controlSurface.setSelectionEndpoint(endpoint, at: point)
    }

    func clearSelection() -> GhosttyLocalSelectionOutcome {
        controlSurface.clearSelection()
    }

    /// Ends the selection for something other than the screen's own gestures, as input to the pane; the
    /// screen then lets its handles go.
    func endSelection() {
        guard Self.isActive(controlSurface.selectionSnapshot()) else { return }
        _ = clearSelection()
        onLocalSelectionGeometryChange?()
    }

    func selectionSnapshot() -> GhosttyLocalSelectionOutcome {
        controlSurface.selectionSnapshot()
    }

    private static func isActive(_ outcome: GhosttyLocalSelectionOutcome) -> Bool {
        if case .snapshot(let snapshot) = outcome { snapshot.isActive } else { false }
    }

    @discardableResult
    func sendMouseButton(_ event: GhosttySurfaceMouseButtonEvent) -> Bool {
        guard rendererIsAvailable else { return false }
        return controlSurface.sendMouseButton(event)
    }

    func sendMousePosition(
        _ position: CGPoint,
        mods: GhosttySurfaceKeyEvent.Mods = []
    ) {
        guard rendererIsAvailable else { return }
        _ = controlSurface.sendMousePosition(position, mods: mods)
    }

    func sendMouseScroll(_ event: GhosttySurfaceMouseScrollEvent) {
        guard rendererIsAvailable else { return }
        _ = controlSurface.sendMouseScroll(event)
        refreshInteractionState()
    }

    @discardableResult
    func scrollToPosition(row: UInt64, cellOffset: Double) -> GhosttySurfaceScrollState {
        guard rendererIsAvailable else { return scrollState }
        let next = setViewport(row: row, cellOffset: cellOffset)
        guard next != scrollState else { return scrollState }
        scrollState = next
        onScrollStateChange?()
        onScrollPositionChange?()
        onLocalSelectionGeometryChange?()
        return scrollState
    }

    /// Where this surface's viewport sits, as rows above the bottom, so another terminal of the same pane
    /// can open at the same place.
    var keptScrollPosition: GhosttyKeptScrollPosition {
        refreshInteractionState()
        return followedScrollPosition
    }

    /// Where the pane's scroll sits, in rows above its followed bottom: with the tall grid, a rest in the grid's
    /// region above it counts too (`GhosttyKeptScrollPosition.init(_:grid:)`). Reads the state as it is.
    var followedScrollPosition: GhosttyKeptScrollPosition {
        GhosttyKeptScrollPosition(placeScrollState, grid: gridScroll)
    }

    /// The scroll state the place is counted and laid out at: Ghostty's, but at its bottom while a pin waits for a
    /// frame drawn at the viewport it moved up (`GhosttyPaneGridScroll.pinAwaitsFrame`), as the frames on screen
    /// until then were drawn there and show the place from the rest in the grid; and at the pinned row while the
    /// viewport goes back from a pin (`pinReturnRow`), until a frame drawn at its own row shows.
    var placeScrollState: GhosttySurfaceScrollState {
        let state = scrollState
        if gridScroll.pinAwaitsFrame, state.offset < state.maxRow {
            return GhosttySurfaceScrollState(total: state.total, offset: state.maxRow, len: state.len, cellOffset: 0)
        }
        // Ghostty stopped its viewport at the follow limit, and no frame drawn there is on screen yet: as for a pin.
        if followLimitRow != nil, gridScroll.wantsPin, state.offset < state.maxRow {
            return GhosttySurfaceScrollState(total: state.total, offset: state.maxRow, len: state.len, cellOffset: 0)
        }
        if let row = gridScroll.pinReturnRow {
            return GhosttySurfaceScrollState(total: state.total, offset: row, len: state.len, cellOffset: 0)
        }
        return state
    }

    /// How many rows the pane sits above its followed bottom, for the scroll to bottom button.
    var rowsAboveFollowedBottom: UInt64 {
        guard case .rowsAboveBottom(let rows, _) = followedScrollPosition else { return 0 }
        return rows
    }

    /// Rows output added below the view since it left the followed bottom (`GhosttyNewRowsBelow`). The user sees no
    /// count; UI tests read it (`terminal.scroll.newRows`).
    var newRowsBelow: UInt64 { newRows.count }
    private var newRows = GhosttyNewRowsBelow()

    /// Takes the pane's newest row and whether its view shows the followed bottom (`GhosttyNewRowsBelow.update`), as
    /// the pane's scroll container lays it out.
    func noteNewRowsBelow(showsFollowedBottom: Bool) {
        guard scrollRoute == .viewport else {
            newRows = GhosttyNewRowsBelow()
            return
        }
        let newest = GhosttyNewRowsBelow.newestRow(maxRow: scrollState.maxRow, travelRows: gridScroll.travelRows)
        guard newRows.update(newestRow: newest, rows: scrollState.len, showsFollowedBottom: showsFollowedBottom)
        else { return }
        noteNewRowsBelowChangedForTesting()
    }

    /// Only UI tests that read the count (VOICEMUX_UI_TEST_NEW_ROWS) hear of a new one: nothing on screen
    /// shows it, so output while scrolled up wakes nothing else.
    private func noteNewRowsBelowChangedForTesting() {
        #if DEBUG
        if GhosttyScrollToBottomTracker.countsNewRows { onScrollPositionChange?() }
        #endif
    }

    /// Moves the viewport to `position`, counted up from this surface's bottom. A history shorter than that
    /// can't show the lines the user was reading, so it opens at the bottom, on live output. A pane whose
    /// scrolling doesn't move its viewport stays as it is.
    func restore(_ position: GhosttyKeptScrollPosition) {
        guard case .rowsAboveBottom(let rows, let cellOffset) = position else { return }
        refreshInteractionState()
        guard scrollRoute == .viewport else { return }
        // Counted up from the followed bottom: through the tall grid's region first, then the history.
        let placed = gridScroll.place(rowsAboveFollowedBottom: rows, cellOffset: cellOffset, maxRow: scrollState.maxRow)
        scrollToPosition(row: placed.row, cellOffset: placed.cellOffset)
        setGridRest(placed.gridRestRows)
    }

    /// Rests the pane's scroll `rows` below the tall grid's top row, or follows its bottom for nil, and has the
    /// scroll container show it.
    private func setGridRest(_ rows: UInt64?) {
        var grid = gridScroll
        let changed = rows.map { grid.rest(atRows: $0, targetRows: grid.travelRows) } ?? grid.follow()
        guard changed else { return }
        gridScroll = grid
        onScrollStateChange?()
        onScrollPositionChange?()
    }

    /// The viewport's rows from the window's top: below a rest in the tall grid's region, the rows the surface
    /// moved up past it are off the window.
    func visibleTopRows() -> [String] {
        let rows = viewportRowsBelowGridRest() ?? []
        return Array(rows.prefix(GhosttyKeptScrollAnchor.rowCount)).map(Self.trimmingTrailingSpaces)
    }

    /// Rows of the viewport above the window's top: at Ghostty's bottom with a rest in the tall grid's region, the
    /// rest's rows, which the surface moved up off the window; with the viewport pinned ahead of a rest
    /// (`GhosttyPaneGridScroll.pin`), the pin's lift; else none.
    private var gridRestHiddenRows: UInt64 {
        // Pinned, or going back from a pin: the place's row less the viewport's, which is the lift while pinned.
        if let place = gridScroll.pinPlaceRow(pinnedRow: scrollState.offset) {
            return place > scrollState.offset ? place - scrollState.offset : 0
        }
        if let lift = gridScroll.pinLiftRows { return lift }
        return scrollState.offset >= scrollState.maxRow ? gridScroll.restRows ?? 0 : 0
    }

    /// The viewport's rows from the window's top (`gridRestHiddenRows` dropped).
    private func viewportRowsBelowGridRest() -> [String]? {
        controlSurface.readViewportRows().map { Array($0.dropFirst(Int(gridRestHiddenRows))) }
    }

    /// Where this surface's viewport sits, with the text of its top rows, for a reconnect's new terminal.
    var keptScrollAnchor: GhosttyKeptScrollAnchor {
        let position = keptScrollPosition
        guard case .rowsAboveBottom = position else { return .bottom }
        return GhosttyKeptScrollAnchor(position: position, topRows: visibleTopRows(), travelRows: gridScroll.travelRows)
    }

    /// Moves the viewport to where `anchor`'s pane was: to the same rows above the bottom, then, when those
    /// rows aren't the anchor's, to where its rows are found again, nearest that place. Output printed while the
    /// connection was down moves the bottom, so the count alone would land too low. When the rows can't be found
    /// (rewrapped by a width change, or out of the history), the count stands.
    ///
    /// Returns true while the place isn't settled: its rows still to come (findable, but not found yet), or found
    /// but not yet still for the stable window. `onAnchorSettled` then says when it is, or when the hold ends.
    @discardableResult
    func restore(_ anchor: GhosttyKeptScrollAnchor) -> Bool {
        guard case .rowsAboveBottom(let rows, _) = anchor.position else { return false }
        // A new terminal hasn't traveled yet: the place counts rows in the old one's travel.
        updateGridScroll { $0.carry(travelRows: anchor.travelRows) }
        guard let placed = hold(anchor, searchingScreens: Self.maxScreensSearched) else {
            VoiceMuxLog.info(.reconnect, "anchor.skipped", ["reason": "not_viewport"])
            return false
        }
        VoiceMuxLog.info(.reconnect, "anchor.restored", [
            "rows_above_bottom": rows,
            "findable": anchor.isFindable,
            "found": placed.distance != nil,
            "distance": placed.distance ?? 0,
            "history_rows": scrollState.maxRow,
        ])
        // The restored place is the one a full clear puts back, until the user scrolls.
        scrolledAnchor = anchor
        scrolledAnchorReadAt = .now
        return placed.isAwaitingRows || heldAnchor?.isStable == false
    }

    /// Moves the viewport to `anchor`'s rows above the bottom, then to its rows, looked for over `searchingScreens`
    /// screens nearest there, and holds the place there (`heldAnchor`). How far it moved for the rows (nil when they
    /// weren't found) and whether they are still to come; nil when the pane's scrolling doesn't move its viewport.
    private func hold(
        _ anchor: GhosttyKeptScrollAnchor,
        searchingScreens: Int
    ) -> (distance: Int?, isAwaitingRows: Bool)? {
        restore(anchor.position)
        guard scrollRoute == .viewport else { return nil }
        anchorSearch.screens = searchingScreens
        let moved = showAnchorRows(anchor)
        let isAwaitingRows = anchor.isFindable && moved == nil
        heldAnchor = GhosttyHeldAnchorPolicy(
            anchor: anchor, isAwaitingRows: isAwaitingRows, total: scrollState.total, at: .now
        )
        scheduleHeldAnchorStable()
        return (moved, isAwaitingRows)
    }

    /// Moves the viewport to `anchor`'s rows, found nearest where it is now. The rows it moved (negative up), 0
    /// when they were on screen already, or nil when they weren't found.
    @discardableResult
    private func showAnchorRows(_ anchor: GhosttyKeptScrollAnchor) -> Int? {
        guard anchor.isFindable, case .rowsAboveBottom(_, let cellOffset) = anchor.position else { return nil }
        let current = scrollState.offset
        guard let found = findRows(anchor.topRows, near: current, screens: anchorSearch.screens) else { return nil }
        // At Ghostty's bottom, rows below the viewport's top are in the tall grid's region, which the grid's rest
        // shows: found there, the viewport stays, and the distance counts from the window's top row.
        if current >= scrollState.maxRow, found > current {
            return Int(found) - Int(current + gridRestHiddenRows)
        }
        if found != current { scrollToPosition(row: found, cellOffset: cellOffset) }
        return Int(found) - Int(current)
    }

    /// After a terminal change while a restored place is held: back to its rows, or, when they can't be found
    /// and the change dropped the viewport to the bottom, back to its rows above the bottom. A change that left
    /// the rows on screen does nothing, and a search runs under the frame the pane shows (`coverAnchorSearch`), so
    /// only the place itself, or where its rows moved to, reaches the screen. True while it holds.
    private func followHeldAnchor(sentInput: Bool) -> Bool {
        guard var held = heldAnchor else { return false }
        let now = ContinuousClock.now
        let decision = held.terminalChanged(
            sentInput: sentInput,
            isViewport: scrollRoute == .viewport,
            isAtBottom: followedScrollPosition == .bottom,
            offset: scrollState.offset,
            total: scrollState.total,
            at: now
        ) { viewportRowsBelowGridRest() }
        heldAnchor = held
        switch decision {
        case .keep:
            settleHeldAnchorIfStable(at: now)
            return true
        case .found:
            settleAnchorFound(distance: 0, restoredAt: held.restoredAt, at: now)
            settleHeldAnchorIfStable(at: now)
            return true
        case .release(let reason):
            releaseHeldAnchor(reason: reason.rawValue)
            return false
        case .search:
            break
        }
        coverAnchorSearch()
        let start = anchorSearch.begin(at: scrollState.offset)
        var moved = showAnchorRows(held.anchor)
        let droppedToBottom = followedScrollPosition == .bottom
        if droppedToBottom {
            restore(held.anchor.position)
            moved = showAnchorRows(held.anchor)
        }
        let didMove = scrollState.offset != start
        uncoverAnchorSearch(moved: didMove || anchorSearch.looked)
        let isFirstFind = heldAnchor?.searched(
            found: moved != nil, moved: didMove, offset: scrollState.offset, at: now
        ) ?? false
        if didMove {
            VoiceMuxLog.debug(.reconnect, "anchor.reapplied", [
                "found": moved != nil, "distance": moved ?? 0, "dropped_to_bottom": droppedToBottom,
            ])
        }
        if isFirstFind { settleAnchorFound(distance: moved ?? 0, restoredAt: held.restoredAt, at: now) }
        settleHeldAnchorIfStable(at: now)
        return true
    }

    /// The rows a restored place waited for are on screen: the wait for them is over, and a cleared place is put
    /// back. A reconnect's last screen waits on until they are stable too (`settleHeldAnchorIfStable`).
    private func settleAnchorFound(distance: Int, restoredAt: ContinuousClock.Instant, at now: ContinuousClock.Instant) {
        VoiceMuxLog.info(.reconnect, "anchor.found", [
            "distance": distance, "after_ms": Int((now - restoredAt) / .milliseconds(1)),
        ])
        if placingPlace != nil { finishClearedPlace(found: true, distance: distance) }
    }

    /// The held place's found rows haven't moved for the policy's stable window: the place is settled
    /// (`onAnchorSettled`), so a reconnect's last screen gives way to it. Otherwise waits for the window's end.
    private func settleHeldAnchorIfStable(at now: ContinuousClock.Instant = .now) {
        guard var held = heldAnchor else { return }
        if held.settleIfStable(at: now) {
            heldAnchor = held
            logAnchorStable(held, at: now)
            onAnchorSettled?(.found)
        }
        scheduleHeldAnchorStable()
    }

    /// Wakes at the held place's stable deadline, so a place whose pane goes quiet still settles.
    private func scheduleHeldAnchorStable() {
        heldAnchorStableTimer?.cancel()
        heldAnchorStableTimer = nil
        guard let deadline = heldAnchor?.stableDeadline else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.settleHeldAnchorIfStable() }
        }
        heldAnchorStableTimer = item
        let delay = ContinuousClock.now.duration(to: deadline)
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .nanoseconds(Int(max(0, delay / .nanoseconds(1)))),
            execute: item
        )
    }

    private func logAnchorStable(_ held: GhosttyHeldAnchorPolicy, at now: ContinuousClock.Instant) {
        VoiceMuxLog.info(.reconnect, "anchor.stable", [
            "after_ms": Int((now - held.restoredAt) / .milliseconds(1)),
            "reapplied": held.reapplied,
            "searches": held.searches,
        ])
    }

    /// Holds the frame the pane shows over its terminal while a held place's search moves the viewport to look,
    /// so the looks stay behind it (`uncoverAnchorSearch` lets it go). Input lets it go at once, cut away.
    ///
    /// The frame is the one the layer shows as the search starts. If the renderer presented the change's own
    /// position before main handled the change, that frame is the wrong position, shown for the search and
    /// `placeDelay`, about 50 ms. Taking it earlier doesn't help: `terminalDidChange` runs in one main turn with no
    /// presentation between its start and this read, the renderer's frames reach the layer on main, and keeping each
    /// presented frame would read an IOSurface every frame. A row read in GhosttyKit that doesn't move the viewport
    /// would remove the cover altogether.
    private func coverAnchorSearch() {
        guard view.window != nil else { return }
        beginRedrawSettle(.anchorSearch, isSceneActive: isVisible) { currentFrame() }
    }

    /// The search set the final position. A frame the search held is cut away, never crossfaded, which would show
    /// two positions over each other: at once when the viewport never left its place, or once the renderer has drawn
    /// the final position under it when it moved or looked elsewhere (`moved`). A hold a resize started goes on.
    private func uncoverAnchorSearch(moved: Bool) {
        guard redrawSettle.isHolding else { return }
        if let summary = redrawSettle.placed(moved: moved, at: .now) {
            finishRedrawSettle(summary)
        } else {
            scheduleRedrawSettle()
        }
    }

    // MARK: Scrolled place

    /// The user's scroll came to rest: above the bottom its place is kept (`scrolledAnchor`), at the bottom none is.
    func noteScrollRested() {
        readScrolledAnchor()
    }

    /// Reads the place the viewport shows now, or none at the bottom or when the pane's scrolling doesn't move it.
    private func readScrolledAnchor() {
        scrolledAnchorReadAt = .now
        guard scrollRoute == .viewport, case .rowsAboveBottom = followedScrollPosition else {
            scrolledAnchor = nil
            return
        }
        scrolledAnchor = GhosttyKeptScrollAnchor(
            position: followedScrollPosition, topRows: keptPlaceTopRows(), travelRows: gridScroll.travelRows
        )
    }

    /// The terminal changed with a place kept: at most every `scrolledAnchorRefresh`, it is read again on the next
    /// main turn, so its count of rows above the bottom follows the history. Only a time is compared here.
    private func noteOutputForScrolledAnchor() {
        guard scrolledAnchor != nil, !isScrolledAnchorRefreshScheduled,
              let readAt = scrolledAnchorReadAt, ContinuousClock.now - readAt >= Self.scrolledAnchorRefresh
        else { return }
        isScrolledAnchorRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in self?.refreshScrolledAnchor() }
    }

    /// Reads the kept place again, while nothing else has the viewport: no frame held over a redraw, no held place
    /// following its rows. A viewport output left at the bottom keeps the place as it was: only a clear does that
    /// with nobody scrolling, and the place is what the clear puts back. The user's rest, the scroll to bottom
    /// button or typing drop it.
    private func refreshScrolledAnchor() {
        isScrolledAnchorRefreshScheduled = false
        guard scrolledAnchor != nil, !redrawSettle.isHolding, heldAnchor == nil, !isViewportBehindFeed,
              case .rowsAboveBottom = followedScrollPosition
        else { return }
        readScrolledAnchor()
    }

    /// The user took over the viewport (a scroll, the scroll to bottom button): a held place no longer applies, and
    /// a cleared place isn't put back; the frame held for either gives way at once. The kept place goes too, so a
    /// clear during the scroll holds nothing and can't put the last rest back over it: the scroll's rest keeps the
    /// next one (`noteScrollRested`).
    func releaseHeldAnchor() {
        let keptPlace = clearedPlace != nil || placingPlace != nil
        clearedPlace = nil
        placingPlace = nil
        scrolledAnchor = nil
        releaseHeldAnchor(reason: "user")
        guard keptPlace, redrawSettle.isHolding, let summary = redrawSettle.noteInput(at: .now) else { return }
        finishRedrawSettle(summary)
    }

    private func releaseHeldAnchor(reason: String) {
        guard let held = heldAnchor else { return }
        heldAnchor = nil
        heldAnchorStableTimer?.cancel()
        heldAnchorStableTimer = nil
        VoiceMuxLog.info(.reconnect, "anchor.released", [
            "reason": reason, "found": !held.isAwaitingRows, "reapplied": held.reapplied, "searches": held.searches,
            "changes": held.changes, "skipped": held.skipped,
        ])
        // Rows found but still moving when the hold ends: the place is where the hold left it.
        if held.isAwaitingRows {
            onAnchorSettled?(.released(reason))
        } else if !held.isStable {
            onAnchorSettled?(.found)
        }
        // A cleared place whose rows never came stands at its rows above the bottom.
        if placingPlace != nil { finishClearedPlace(found: false, distance: nil) }
    }

    // MARK: Cleared place

    /// A full clear of the pane (Claude Code clears and reprints its history) while the user is scrolled up to a
    /// kept place (`scrolledAnchor`): holds the frame the pane shows, that place, as a `clear` hold, and once the
    /// hold ends puts the place back under the frame (`placeAfterClear`). A held place's own searches stop, as they
    /// would look through the reprint. False when there is no place to keep, a hold is already up, or none started.
    @discardableResult
    func beginRedrawSettleKeepingPlace(isSceneActive: Bool = true) -> Bool {
        guard let anchor = scrolledAnchor, scrollRoute == .viewport, !redrawSettle.isHolding else { return false }
        beginRedrawSettle(.clear, isSceneActive: isSceneActive) { currentFrame() }
        guard redrawSettle.isHolding else { return false }
        releaseHeldAnchor(reason: "cleared")
        clearedPlace = ClearedPlace(anchor: anchor, clearedAt: .now)
        return true
    }

    /// The clear's hold ended: its frame stays, now a search's (`anchorSearch`), while the place is put back under
    /// it, found by its rows over `clearedPlaceSearchScreens` screens nearest its rows above the bottom. Rows still
    /// to come are awaited under the frame (`awaitClearedPlace`), each change looking for them as a held place
    /// does, and the frame is cut away only once the place is set (`finishClearedPlace`). So only the place, held
    /// and then put back, reaches the screen; never the bottom, a look of the search, or part of the reprint.
    private func placeAfterClear(_ place: ClearedPlace, after summary: GhosttyRedrawSettle.Summary) {
        onRedrawSettled?(summary.showing(redrawSettleHeldFrame))
        awaitsResizeChange = false
        // Each hold gets its own interval, with its own ending; the frame stays over both.
        endRedrawHoldSignpost("ended=\(summary.ending.rawValue) outputs=\(summary.outputs)")
        redrawHoldSignpost = Self.signposter.beginInterval(
            "Redraw hold", id: Self.signposter.makeSignpostID(),
            "cause=\(GhosttyRedrawSettle.Cause.anchorSearch.rawValue, privacy: .public)"
        )
        let now = ContinuousClock.now
        redrawSettle.begin(.anchorSearch, at: now)
        redrawSettle.awaitPlace(by: now + GhosttyHeldAnchorPolicy.limit)
        var place = place
        place.placingSince = now
        placingPlace = place
        refreshInteractionState()
        guard let placed = hold(place.anchor, searchingScreens: Self.clearedPlaceSearchScreens) else {
            finishClearedPlace(found: false, distance: nil)
            return
        }
        if placed.isAwaitingRows {
            awaitClearedPlace()
        } else {
            finishClearedPlace(found: placed.distance != nil, distance: placed.distance)
        }
    }

    /// While a cleared place's rows are awaited: the frame waits for them until the history has stopped growing
    /// for the held place's quiet (the reprint is in, without them), or its limit from the clear's hold's end.
    private func awaitClearedPlace() {
        guard let since = placingPlace?.placingSince, let held = heldAnchor, held.isAwaitingRows else { return }
        redrawSettle.awaitPlace(
            by: min(since + GhosttyHeldAnchorPolicy.limit, held.lastActivity + GhosttyHeldAnchorPolicy.quiet)
        )
        scheduleRedrawSettle()
    }

    /// The cleared place's rows didn't come in time: it stands at its rows above the bottom.
    private func giveUpClearedPlace(at now: ContinuousClock.Instant) {
        let since = placingPlace?.placingSince ?? now
        releaseHeldAnchor(reason: now >= since + GhosttyHeldAnchorPolicy.limit ? "limit" : "quiet")
        finishClearedPlace(found: false, distance: nil)
    }

    /// The cleared place is set: found (`distance` rows from its rows above the bottom), or, not found, at its rows
    /// above the bottom, as before the place was kept. Logged as `redraw.place`; the frame is cut away once it has
    /// been drawn, and the place shown is kept from now.
    private func finishClearedPlace(found: Bool, distance: Int?) {
        guard let place = placingPlace else { return }
        placingPlace = nil
        let now = ContinuousClock.now
        if !found { restoreStandingInHistory(place.anchor.position) }
        var rowsBefore: UInt64 = 0
        if case .rowsAboveBottom(let rows, _) = place.anchor.position { rowsBefore = rows }
        VoiceMuxLog.info(.terminal, "redraw.place", [
            "surface": ghosttyDiagnosticShortID(id),
            "found": found,
            "distance": distance ?? 0,
            "rows_above_bottom_before": rowsBefore,
            "rows_above_bottom": scrollState.rowsAboveBottom,
            "waited_ms": Int((now - (place.placingSince ?? now)) / .milliseconds(1)),
            "after_ms": Int((now - place.clearedAt) / .milliseconds(1)),
        ])
        redrawSettle.place(at: now)
        scheduleRedrawSettle()
        readScrolledAnchor()
    }

    /// The row where `rows`' text starts, the match nearest `expected`, looked for a screen at a time outward
    /// from it, `screens` screens at most. The text is compared without spaces or line breaks, so rows wrapped at
    /// another width (the window went to another client's size while this one was away) still match. The surface
    /// is moved to look and put back; nil when the text isn't in the history.
    private func findRows(_ rows: [String], near expected: UInt64, screens: Int) -> UInt64? {
        let key = Array(GhosttyKeptScrollAnchor.normalized(rows.joined()))
        guard key.count >= GhosttyKeptScrollAnchor.minimumKeyLength else { return nil }
        let maxRow = scrollState.maxRow
        let screen = scrollState.len
        guard screen > 1 else { return nil }
        // Screens overlap, so text across one screen's lower edge is whole in the next.
        let overlap = min(screen - 1, Self.screenOverlap)
        let step = screen - overlap
        var starts = Array(stride(from: UInt64(0), through: maxRow, by: Int(step)))
        if starts.last != maxRow { starts.append(maxRow) }
        func distance(_ row: UInt64) -> UInt64 { row > expected ? row - expected : expected - row }
        starts.sort { distance($0) < distance($1) }
        var best: UInt64?
        defer { _ = setViewport(row: expected, cellOffset: scrollState.cellOffset) }
        for start in starts.prefix(screens) {
            if let best, distance(start) > distance(best) + screen { break }
            anchorSearch.look(at: start, away: start != expected || scrollState.cellOffset != 0)
            _ = setViewport(row: start, cellOffset: 0)
            guard let shown = controlSurface.readViewportRows() else { continue }
            // The screen's text without spaces or breaks, with the row each character is on.
            var text: [Character] = []
            var rowOf: [Int] = []
            for (index, row) in shown.enumerated() {
                for character in GhosttyKeptScrollAnchor.normalized(row) {
                    text.append(character)
                    rowOf.append(index)
                }
            }
            guard text.count >= key.count else { continue }
            for offset in 0...(text.count - key.count) where text[offset] == key[0] {
                guard Array(text[offset..<(offset + key.count)]) == key else { continue }
                let row = start + UInt64(rowOf[offset])
                if best.map({ distance(row) < distance($0) }) ?? true { best = row }
            }
        }
        return best
    }

    /// Sets the terminal's viewport. Every move this surface makes goes through here, so the tests can count them.
    private func setViewport(row: UInt64, cellOffset: Double) -> GhosttySurfaceScrollState {
        #if DEBUG
        if GhosttySurfaceScreenPerfProbe.isEnabled {
            viewportOffsetSetsForTesting += 1
            if !redrawSettle.isHolding { unheldViewportOffsetSetsForTesting += 1 }
        }
        onViewportSetForTesting?()
        viewportSetsForTesting += 1
        #endif
        // Ghostty drops a follow limit when its viewport is moved.
        followLimitRow = nil
        let state = controlSurface.scrollToPosition(row: row, cellOffset: cellOffset)
        onViewportTold?()
        return state
    }

    #if DEBUG
    func readViewportRowsForTesting() -> [String]? {
        controlSurface.readViewportRows()?.map(Self.trimmingTrailingSpaces)
    }

    /// The rows a frame drew at `scroll` (`GhosttyFrameRows.scroll`), by their numbers in the screen.
    func readScreenRowsForTesting(drawnAt scroll: GhosttySurfaceScrollState) -> [String]? {
        guard scroll.len <= UInt64(UInt32.max) else { return nil }
        return controlSurface.readScreenRows(firstRow: scroll.offset, count: UInt32(scroll.len))?
            .map(Self.trimmingTrailingSpaces)
    }

    /// Follows the scroll state for `redrawPosition` (UI tests only, so nothing else reads rows on a scroll):
    /// keeps the top rows while scrolled up, and once a full clear has been reprinted logs where they went. It
    /// only compares states here; every read of the rows happens on a later main turn, so the change that set the
    /// state (`refreshInteractionState`, a scroll) does no more work and nothing reads the terminal inside it.
    private func noteRedrawPosition(from old: GhosttySurfaceScrollState) {
        guard GhosttySurfaceScreenPerfProbe.isEnabled, old != scrollState else { return }
        switch redrawPosition.observe(from: old, to: scrollState, at: .now) {
        case .none:
            break
        case .capture:
            guard !isRedrawPositionCaptureScheduled else { return }
            isRedrawPositionCaptureScheduled = true
            DispatchQueue.main.async { [weak self] in self?.captureRedrawPosition() }
        case .cleared(let clear):
            DispatchQueue.main.asyncAfter(deadline: .now() + GhosttyRedrawPositionProbe.cap) {
                [weak self] in
                self?.measureRedrawPosition(clear, regained: false)
            }
        case .regained(let clear):
            // After the change that regained the rows has been handled, as the user would see it.
            DispatchQueue.main.async { [weak self] in self?.measureRedrawPositionOnceShown(clear) }
        }
    }

    /// Measures a clear whose history is back once no frame is held over the pane, so it measures what the user
    /// sees, not the terminal under a held frame (a cleared place is put back only as its hold ends).
    private func measureRedrawPositionOnceShown(_ clear: Int) {
        guard redrawSettle.isHolding else {
            measureRedrawPosition(clear, regained: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.measureRedrawPositionOnceShown(clear)
        }
    }

    /// Keeps the top rows the pane shows now, unless a clear started since the capture was asked for (its rows
    /// are gone) or the pane went back to its bottom.
    private func captureRedrawPosition() {
        isRedrawPositionCaptureScheduled = false
        guard redrawPosition.clear == nil, scrollState.rowsAboveBottom > 0 else { return }
        redrawPosition.capture(readViewportRowsForTesting() ?? [], offset: scrollState.offset)
    }

    private func measureRedrawPosition(_ clear: Int, regained: Bool) {
        guard let cleared = redrawPosition.finish(clear) else { return }
        let rows = readViewportRowsForTesting() ?? []
        let moved = GhosttyRedrawPositionProbe.moved(from: cleared.topRows, to: rows)
        VoiceMuxLog.info(.terminal, "redraw.position", [
            "surface": ghosttyDiagnosticShortID(id),
            "found": moved != nil,
            "moved": moved.map { "\($0)" } ?? "none",
            "rows_above_bottom_before": cleared.rowsAboveBottom,
            "rows_above_bottom": scrollState.rowsAboveBottom,
            "regained": regained,
            "after_ms": Int((ContinuousClock.now - cleared.at) / .milliseconds(1)),
        ])
        if scrollState.rowsAboveBottom > 0 { redrawPosition.capture(rows, offset: scrollState.offset) }
    }
    #endif

    /// How many rows of one screen the next one looked at shares, so text can't fall between them.
    private static let screenOverlap: UInt64 = 20

    /// How far the search for a reconnect's kept pane's rows goes, in screens: past it the pane opens at the counted
    /// place.
    private static let maxScreensSearched = 200

    private static func trimmingTrailingSpaces(_ row: String) -> String {
        var row = Substring(row)
        while row.last == " " { row = row.dropLast() }
        return String(row)
    }

    /// Changes `gridScroll` for the pane's scroll container, which shows the change itself; the scroll to bottom
    /// button hears of it. True when it changed.
    @discardableResult
    func updateGridScroll(_ change: (inout GhosttyPaneGridScroll) -> Bool) -> Bool {
        // Kept even when nothing the pane shows changed: a travel refused under a held frame is remembered for its end.
        let changed = change(&gridScroll)
        if changed { onScrollPositionChange?() }
        return changed
    }

    /// A frame of the renderer's is on screen, in the main-thread step that set it: rows pushed into the history
    /// before it move a rest in the tall grid with it, and the pane's scroll container shows that in the same step.
    /// `scroll` is the scroll state the frame was drawn at (`GhosttyFrameRows.scroll`, nil from a kit that doesn't
    /// send it): the rest then moves by the rows this frame shows pushed into the history since the frame before it,
    /// neither before the frame that shows them nor after it. Without it, by the rows Ghostty's state had pushed
    /// there when it was last read (`refreshInteractionState`). True when the rest moved.
    @discardableResult
    func rendererShowedFrame(scroll: GhosttySurfaceScrollState? = nil) -> Bool {
        guard let scroll else {
            guard gridScroll.frameShown() else { return false }
            showGridRestMoved("frame")
            return true
        }
        // The follow limit counts from the frame on screen.
        defer { syncFollowLimit() }
        let shown = shownFrameScroll
        shownFrameScroll = scroll
        if let shown, scroll.maxRow > shown.maxRow { lastHistoryGrowthAt = CACurrentMediaTime() }
        // The first frame Ghostty drew at the follow limit, as output took the place past the grid's top: its top
        // row is the place's, which Ghostty's viewport keeps as output comes, as a pin's with no lift.
        if followLimitRow != nil, gridScroll.wantsPin, let shown, shown.offset >= shown.maxRow,
           scroll.offset < scroll.maxRow {
            followLimitRow = nil
            gridScroll.pin(liftRows: 0)
            gridScroll.pinnedFrameShown()
            if scrollState.offset != scroll.offset { refreshInteractionState() }
            VoiceMuxLog.debug(.terminal, "grid.limitShown", [
                "surface": ghosttyDiagnosticShortID(id), "rows": Int(scroll.maxRow - scroll.offset),
            ])
            schedulePinReturn()
            onScrollStateChange?()
            onScrollPositionChange?()
            return true
        }
        // The first frame drawn away from the pinned row while the viewport goes back from a pin: the place is its
        // own again.
        if let row = gridScroll.pinReturnRow, scroll.offset != row, gridScroll.pinReturnShown(maxRow: scroll.maxRow) {
            // Drawn at the follow limit, as a burst came before the bottom's frame: the place is in the history at
            // the row Ghostty's viewport keeps.
            if scroll.offset < scroll.maxRow {
                followLimitRow = nil
                if scrollState.offset != scroll.offset { refreshInteractionState() }
            }
            VoiceMuxLog.debug(.terminal, "grid.pinReturned", [
                "surface": ghosttyDiagnosticShortID(id), "rest": gridScroll.restRows.map(Int.init) ?? -1,
            ])
            onScrollStateChange?()
            onScrollPositionChange?()
            return true
        }
        // The first frame drawn at the viewport a pin moved up: the window's top is the pin's lift below its top row.
        if gridScroll.pinAwaitsFrame, scroll.offset < scroll.maxRow, gridScroll.pinnedFrameShown() {
            VoiceMuxLog.debug(.terminal, "grid.pinShown", [
                "surface": ghosttyDiagnosticShortID(id), "lift": Int(gridScroll.pinLiftRows ?? 0),
            ])
            schedulePinReturn()
            onScrollStateChange?()
            onScrollPositionChange?()
            return true
        }
        guard let shown, scrollRoute == .viewport, shown.offset >= shown.maxRow, scroll.offset >= scroll.maxRow,
              scroll.maxRow > shown.maxRow, gridScroll.historyGrew(byRows: scroll.maxRow - shown.maxRow)
        else { return false }
        if gridScroll.takePinOverrun() {
            Self.pinOverruns += 1
            VoiceMuxLog.debug(.terminal, "grid.pinOverrun", [
                "surface": ghosttyDiagnosticShortID(id), "pastTop": Int(gridScroll.rowsPastTop),
                "count": Self.pinOverruns,
            ])
        }
        showGridRestMoved("frameScroll", maxRow: scroll.maxRow)
        pinAheadOfGridTop(frame: scroll)
        return true
    }

    /// Bursts that pushed a rest past the grid's top before a frame at the viewport its pin moved came, this run
    /// (`GhosttyPaneGridScroll.pinOverrun`): the window showed the grid's top for a frame, as before the pin.
    private(set) static var pinOverruns = 0

    /// Output pushed a rest in the grid up (`GhosttyPaneGridScroll.wantsPin`): Ghostty's viewport goes up to a row
    /// above the place now, while the frames it draws at its bottom still show it, rather than once the place went
    /// past the grid's top, when they no longer did. A row above its bottom at most, so it keeps that row as output
    /// comes; on the place, when the place is in the history by Ghostty's newer state.
    /// `frame` is the scroll state of the frame on screen, which the rest counts from.
    private func pinAheadOfGridTop(frame: GhosttySurfaceScrollState) {
        guard scrollRoute == .viewport, gridScroll.wantsPin, let rest = gridScroll.restRows,
              scrollState.maxRow > 0, frame.offset >= frame.maxRow, !liveViewportLeftItsBottom
        else { return }
        let place = frame.maxRow + rest
        let row = min(scrollState.maxRow - 1, place)
        guard gridScroll.pin(liftRows: place - row) else { return }
        let moved = scrollToPosition(row: row, cellOffset: 0)
        guard moved.offset == row else {
            gridScroll.unpin()
            return
        }
        VoiceMuxLog.debug(.terminal, "grid.pinned", [
            "surface": ghosttyDiagnosticShortID(id), "rest": Int(rest), "lift": Int(place - row),
        ])
    }

    /// The user's scroll came to rest (`GhosttyPaneGridScroll.userRest`): a rest in the grid pins now, counted from
    /// the frame on screen, rather than once output pushed it, when one burst can take it past the top before a pin.
    func pinAtGridRest() {
        guard let frame = shownFrameScroll,
              CACurrentMediaTime() - lastHistoryGrowthAt < Self.pinIdleReturn
        else { return }
        pinAheadOfGridTop(frame: frame)
    }

    /// When rows last went into the history in a frame on screen (`rendererShowedFrame`).
    private var lastHistoryGrowthAt: CFTimeInterval = -.infinity

    /// How long a pin outlives the last rows pushed into the history (`schedulePinReturn`), and how recent output
    /// must be for a rest to pin (`pinAtGridRest`): a pane at rest with no output coming isn't pinned.
    static var pinIdleReturn: CFTimeInterval = 1

    private var pinReturnGeneration = 0

    /// The row Ghostty's viewport stops at rather than follow its bottom past it (`GhosttyKitControlSurface
    /// .setFollowLimit`), as last asked; nil for none.
    var followLimitRow: UInt64?

    /// A rest in the grid with no pin (`GhosttyPaneGridScroll.wantsPin`) has Ghostty stop following its bottom at the
    /// place's row, the window's top counted from the frame on screen: a burst that takes the place past the grid's
    /// top, even one after a stall with no output to pin for, is then drawn at the place rather than at the bottom,
    /// whose frame no longer has the place's rows, and which a pin from here came a frame too late for. Asked again
    /// only when the row changes: output moves the rest up with the bottom, and the place's row stays.
    /// So does a pin going back to the bottom (`GhosttyPaneGridScroll.pinReturnRow`) until a frame drawn there shows:
    /// a burst in between took the place past the grid's top, and the window followed the bottom.
    private func syncFollowLimit() {
        var row: UInt64?
        if scrollRoute == .viewport, !isOnAlternateScreen, gridScroll.wantsPin, let rest = gridScroll.restRows,
           let frame = shownFrameScroll, frame.offset >= frame.maxRow {
            row = frame.maxRow + rest
        } else if scrollRoute == .viewport, !isOnAlternateScreen, let pinned = gridScroll.pinReturnRow,
                  let lift = gridScroll.pinLiftRows, scrollState.offset >= scrollState.maxRow {
            row = pinned + lift
        }
        guard row != followLimitRow else { return }
        followLimitRow = row
        let set = controlSurface.setFollowLimit(row: row)
        if row != nil, !set { followLimitRow = nil }
    }

    /// A shown pin goes back once no rows went into the history for `pinIdleReturn` (`returnPinIfIdle`).
    private func schedulePinReturn() {
        pinReturnGeneration &+= 1
        let generation = pinReturnGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pinIdleReturn) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, generation == self.pinReturnGeneration else { return }
                self.returnPinIfIdle()
            }
        }
    }

    /// No output for `pinIdleReturn`: Ghostty's viewport goes from the pinned row back to the place's own row, the
    /// bottom with a rest in the grid or the place's history row; until a frame drawn there shows, the pane stays laid
    /// out pinned (`GhosttyPaneGridScroll.pinReturnRow`). Output since: it looks again later.
    func returnPinIfIdle() {
        let idle = CACurrentMediaTime() - lastHistoryGrowthAt
        guard scrollRoute == .viewport, gridScroll.pinReturnRow == nil,
              let place = gridScroll.pinPlaceRow(pinnedRow: scrollState.offset)
        else { return notePinReturnSkipped() }
        guard idle >= Self.pinIdleReturn else { return notePinStillBusy(idle: idle) }
        let pinnedRow = scrollState.offset
        let target = min(place, scrollState.maxRow)
        guard target != pinnedRow else {
            // The place is the pinned row itself: no move, the pin just goes.
            let maxRow = scrollState.maxRow
            _ = updateGridScroll { grid in
                grid.settlePin(placeRow: place, maxRow: maxRow)
                return true
            }
            return
        }
        guard gridScroll.beginPinReturn(pinnedRow: pinnedRow) else { return notePinReturnBlocked() }
        let moved = scrollToPosition(row: target, cellOffset: 0)
        guard moved.offset == target else { return notePinReturnRefused(target: target, moved: moved.offset) }
        syncFollowLimit()
        VoiceMuxLog.debug(.terminal, "grid.pinReturning", ["surface": ghosttyDiagnosticShortID(id)])
    }

    /// The user's drag begins on a pinned place: the place is put without the pin first, the rest in the grid with
    /// Ghostty's viewport at its bottom or the history row, as the drag moves the viewport from there. A pin still
    /// waiting for its frame goes back to the bottom with its rest.
    func settlePinForDrag() {
        guard gridScroll.pinLiftRows != nil else { return }
        let maxRow = scrollState.maxRow
        var row = maxRow
        if let place = gridScroll.pinPlaceRow(pinnedRow: scrollState.offset) {
            _ = updateGridScroll { grid in
                grid.settlePin(placeRow: place, maxRow: maxRow)
                return true
            }
            if place < maxRow { row = place }
        } else {
            _ = updateGridScroll { $0.unpin() }
        }
        if scrollState.offset != row { _ = scrollToPosition(row: row, cellOffset: 0) }
    }

    /// The scroll state of the last frame on screen that carried one. Once one has, only frames move a rest in the
    /// grid for rows pushed into the history.
    private var shownFrameScroll: GhosttySurfaceScrollState?

    /// The scroll state the frame on screen was drawn at, when the kit sends it (`GhosttyFrameRows.scroll`).
    var shownFrameScrollState: GhosttySurfaceScrollState? { shownFrameScroll }

    /// How long rows pushed into the history wait for a frame to show them before a rest moves without one.
    static let historyFrameFallback: TimeInterval = 0.1

    /// `maxRow` is Ghostty's bottom row in the frame that showed the rows pushed into the history: a place pushed past
    /// the grid's top goes up from there, as the rows after it aren't on screen yet.
    private func showGridRestMoved(_ by: String, maxRow: UInt64? = nil) {
        VoiceMuxLog.debug(.terminal, "grid.restFollowedHistory", [
            "surface": ghosttyDiagnosticShortID(id), "by": by, "rest": gridScroll.restRows.map(Int.init) ?? -1,
            "pastTop": Int(gridScroll.rowsPastTop),
        ])
        takeRowsPastGridTop(maxRow: maxRow ?? scrollState.maxRow)
        onScrollStateChange?()
        onScrollPositionChange?()
    }

    /// A rest at the grid's top row pushed on past it into the history: Ghostty's viewport goes up by those rows from
    /// `maxRow`, and keeps its place there by itself as more come.
    private func takeRowsPastGridTop(maxRow: UInt64) {
        let rows = gridScroll.takeRowsPastTop()
        guard rows > 0 else { return }
        scrollToPosition(row: maxRow - min(rows, maxRow), cellOffset: 0)
    }

    /// A clear or tmux's new size for the pane: it follows its bottom again, and the next frame's rows set how far
    /// the tall grid travels. Under a held redraw frame, once the hold ends (`thawGridScroll`).
    func resetGridScroll() {
        let wasResting = gridScroll.restRows != nil || gridScroll.slideRestRows != nil
        gridScroll.reset()
        // Only a rest given up moves the pane now; the travel waits for the next frame.
        guard wasResting, gridScroll.restRows == nil, gridScroll.slideRestRows == nil else { return }
        onScrollStateChange?()
        onScrollPositionChange?()
    }

    /// The held redraw frame went: what waited under it for the tall grid (a reset, rows pushed into the history)
    /// applies, and the pane's scroll container shows it, taking the travel from the frame on screen.
    private func thawGridScroll() {
        guard gridScroll.thaw() else { return }
        takeRowsPastGridTop(maxRow: scrollState.maxRow)
        onScrollStateChange?()
        onScrollPositionChange?()
    }

    /// Returns a pane whose scrolling moves its own viewport to its newest row, and leaves it no kept place.
    func scrollViewportToBottom() {
        onInputSent?()
        releaseHeldAnchor()
        scrolledAnchor = nil
        refreshInteractionState()
        guard scrollRoute == .viewport else { return }
        // A scroll still in flight stops first, where it is, so its last offset can't move the viewport back up.
        // Stopping it ends it as a rest (`noteScrollRested`), which keeps the place it stopped at: the place this
        // leaves, which a later full clear would put back. So the kept place goes once the pane is at its bottom.
        onScrollToBottom?()
        scrollToPosition(row: scrollState.maxRow, cellOffset: 0)
        // The bottom is the followed one: the tall grid's last used row above the toolbar, not its last row.
        setGridRest(nil)
        scrolledAnchor = nil
        if newRows.reset(newestRow: GhosttyNewRowsBelow.newestRow(
            maxRow: scrollState.maxRow, travelRows: gridScroll.travelRows
        ), rows: scrollState.len) {
            noteNewRowsBelowChangedForTesting()
        }
    }

    func notifyLocalSelectionGeometryChanged() {
        onLocalSelectionGeometryChange?()
    }

    func isMouseCaptured() -> Bool {
        rendererIsAvailable && controlSurface.isMouseCaptured()
    }

    func diagnosticSummary() -> String {
        "surface=\(ghosttyDiagnosticShortID(id)) handle=\(String(describing: controlSurface.handle)) visible=\(isVisible) focused=\(isFocused) view=\(ghosttyDiagnosticRect(view.frame)) bounds=\(ghosttyDiagnosticRect(view.bounds)) size=\(ghosttyDiagnosticSurfaceSize(controlSurface.currentSize())) scroll=total:\(scrollState.total) offset:\(scrollState.offset) len:\(scrollState.len) route:\(scrollRoute)"
    }
}

// Why a shown pin stays (`returnPinIfIdle`): a phone showed one that outlived its output by minutes, and the log
// had nothing to say why.
extension GhosttyManagedSurface {
    /// How often, in pin-return looks (about a second apart), a pin kept by output still coming is logged.
    static let pinHeldLogEvery = 15

    /// Output still comes: it looks again later, and logs now and then that the pin holds.
    fileprivate func notePinStillBusy(idle: CFTimeInterval) {
        schedulePinReturn()
        guard pinReturnGeneration % Self.pinHeldLogEvery == 0 else { return }
        VoiceMuxLog.debug(.terminal, "grid.pinHeld", [
            "surface": ghosttyDiagnosticShortID(id), "lift": Int(gridScroll.pinLiftRows ?? 0),
            "offset": Int(scrollState.offset), "maxRow": Int(scrollState.maxRow), "idle_ms": Int(idle * 1000)
        ])
    }

    /// No place to go back to: a pin's return already under way, or no pin, is no news; a shown pin is.
    fileprivate func notePinReturnSkipped() {
        guard gridScroll.pinLiftRows != nil, gridScroll.pinReturnRow == nil else { return }
        VoiceMuxLog.info(.terminal, "grid.pinReturnSkipped", [
            "surface": ghosttyDiagnosticShortID(id),
            "reason": scrollRoute != .viewport ? "route" : gridScroll.pinAwaitsFrame ? "awaitsFrame" : "noPlace",
            "offset": Int(scrollState.offset), "maxRow": Int(scrollState.maxRow)
        ])
    }

    /// Under a held frame or a finger it looks again later; otherwise the pin stays, and says so.
    fileprivate func notePinReturnBlocked() {
        if gridScroll.isFrozen || gridScroll.isPinHeld { return schedulePinReturn() }
        VoiceMuxLog.info(.terminal, "grid.pinReturnSkipped", [
            "surface": ghosttyDiagnosticShortID(id), "reason": "notBegun",
            "offset": Int(scrollState.offset), "maxRow": Int(scrollState.maxRow)
        ])
    }

    /// Ghostty's viewport didn't go back: the place is the pin's still.
    fileprivate func notePinReturnRefused(target: UInt64, moved: UInt64) {
        gridScroll.cancelPinReturn()
        VoiceMuxLog.info(.terminal, "grid.pinReturnSkipped", [
            "surface": ghosttyDiagnosticShortID(id), "reason": "viewportStayed", "target": Int(target),
            "moved": Int(moved), "maxRow": Int(scrollState.maxRow)
        ])
    }
}
