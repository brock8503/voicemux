import Foundation

// A turn with the keyboard up over a full-screen program: its rows wait for the keyboard to settle at the new width.
extension TmuxScreenModel {
    /// How long the keyboard's cover stays put at the new width before the program's rows go.
    static let turnCoverQuiet: TimeInterval = 0.3
    /// How long the rows wait with no keyboard: iOS takes it down through a turn and brings it back about half a
    /// second later, so a cover of 0 is likely only the turn's; nor does a turn always report a cover at all.
    static let turnCoverAway: TimeInterval = 1.5

    /// Whether the size for a new viewport waits. A turn (`turned`, a new width) with the keyboard up over a
    /// full-screen program brings its new height first, with the other orientation's keyboard still covering it,
    /// so the rows above the keyboard came out as 1; then iOS takes the keyboard down, and brings it back at the
    /// new width. Each went to tmux, three sizes and reprints for one turn. The size now waits until the keyboard
    /// has settled, and any viewport during the wait waits with it; the size goes with a claim (`claim`) when any
    /// held one had it.
    func holdsAlternateRowsThroughTurn(turned: Bool, claim: Bool) -> Bool {
        if turnCoverSettle != nil {
            turnCoverClaims = turnCoverClaims || claim
            if turned { noteTurnDuringWait() }
            return true
        }
        guard turned, bottomCover > 0, alternateScreenMonitor.isActivePaneOnAlternateScreen else { return false }
        VoiceMuxLog.info(.tmux, "clientSize.turnHeld", ["cover": Int(bottomCover)])
        turnCoverClaims = claim
        armTurnCoverSettle(after: Self.turnCoverAway)
        return true
    }

    /// While the size waits, the keyboard's cover is taken and the wait starts again; false with no wait. A cover
    /// the keyboard last settled on at this width (`settledCovers`) is where it comes to rest, so the size goes at
    /// once: turned back, the rows above the keyboard went about 300 ms after it settled, with the other
    /// orientation's rows showing all that while. The other orientation's cover can come first, so any other cover
    /// still waits.
    func noteBottomCoverThroughTurn(_ points: CGFloat) -> Bool {
        guard turnCoverSettle != nil else { return false }
        bottomCover = points
        if points > 0, let width = lastViewportPointSize?.width, settledCovers[width] == points {
            turnCoverSettle?()
            settleTurnCover()
        } else {
            armTurnCoverSettle(after: points > 0 ? Self.turnCoverQuiet : Self.turnCoverAway)
        }
        return true
    }

    /// The keyboard came to rest covering `points` at the viewport's width: a later turn back to it settles there.
    /// On a turn with no hold, a cover can come before the new viewport and be kept under the old width; a turn
    /// back that matches it then settles early, and the keyboard's real cover sends its rows after, as a cover
    /// after the match does. That is a second size at worst, not wrong rows.
    func noteSettledCover(_ points: CGFloat) {
        guard points > 0, let width = lastViewportPointSize?.width else { return }
        settledCovers[width] = points
    }

    /// Turned again while the size waits (a quick turn back): the wait was for the other width's keyboard, and ran
    /// out under its cover, sending this width's rows above that keyboard and keeping its cover as where this
    /// width's rests; the right rows went a size later. Under the cover the keyboard last settled at here it rests
    /// already, and nothing more may come, so the size goes now; under any other the wait starts again.
    private func noteTurnDuringWait() {
        if bottomCover > 0, let width = lastViewportPointSize?.width, settledCovers[width] == bottomCover {
            turnCoverSettle?()
            settleTurnCover()
        } else {
            VoiceMuxLog.info(.tmux, "clientSize.turnHeldAgain", ["cover": Int(bottomCover)])
            armTurnCoverSettle(after: Self.turnCoverAway)
        }
    }

    private func armTurnCoverSettle(after delay: TimeInterval) {
        turnCoverSettle?()
        turnCoverSettle = clientSizeScheduler.schedule(delay) { [weak self] in
            self?.settleTurnCover()
        }
    }

    /// The wait is over: the size goes at the keyboard's cover, with a claim when any held size had one.
    private func settleTurnCover() {
        turnCoverSettle = nil
        noteSettledCover(bottomCover)
        let claim = turnCoverClaims
        turnCoverClaims = false
        guard let size = lastViewportPointSize, let scale = lastViewportScale else { return }
        prepareInitialViewport(size: size, scale: scale, claimActiveViewport: claim)
    }
}
