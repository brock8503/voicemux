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
            return true
        }
        guard turned, bottomCover > 0, alternateScreenMonitor.isActivePaneOnAlternateScreen else { return false }
        VoiceMuxLog.info(.tmux, "clientSize.turnHeld", ["cover": Int(bottomCover)])
        turnCoverClaims = claim
        armTurnCoverSettle(after: Self.turnCoverAway)
        return true
    }

    /// While the size waits, the keyboard's cover is taken and the wait starts again; false with no wait.
    func noteBottomCoverThroughTurn(_ points: CGFloat) -> Bool {
        guard turnCoverSettle != nil else { return false }
        bottomCover = points
        armTurnCoverSettle(after: points > 0 ? Self.turnCoverQuiet : Self.turnCoverAway)
        return true
    }

    private func armTurnCoverSettle(after delay: TimeInterval) {
        turnCoverSettle?()
        turnCoverSettle = clientSizeScheduler.schedule(delay) { [weak self] in
            guard let self else { return }
            self.turnCoverSettle = nil
            let claim = self.turnCoverClaims
            self.turnCoverClaims = false
            guard let size = self.lastViewportPointSize, let scale = self.lastViewportScale else { return }
            self.prepareInitialViewport(size: size, scale: scale, claimActiveViewport: claim)
        }
    }
}
