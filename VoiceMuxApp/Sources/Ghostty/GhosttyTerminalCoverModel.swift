import CoreGraphics

/// What covers the bottom of the terminal. tmux's rows come from the terminal laid out above the toolbar row and the
/// agent's bar's place (`terminalBottomInset`); the keyboard and the composer don't shrink it, they cover it, so
/// bringing them up or down never sends tmux a client size.
struct GhosttyTerminalCoverModel: Equatable {
    /// How far the software keyboard reaches up from the screen's bottom edge, 0 once it is hidden. It counts
    /// whoever owns the keyboard, the terminal or the composer, and while a dismissal the terminal asked for is
    /// still on screen: the keyboard mode says what the terminal wants, not what covers it.
    let softwareKeyboardOverlapHeight: CGFloat
    /// The whole bottom chrome as laid out: the agent's bar's place, the toolbar row or the composer in its place,
    /// and their padding.
    let bottomChromeHeight: CGFloat
    /// The window's own bottom inset, the home indicator's, under the chrome while no keyboard is up.
    let homeIndicatorHeight: CGFloat
    /// The bottom chrome with only the toolbar row (`toolbarChromeHeight`).
    let toolbarChromeHeight: CGFloat
    /// The agent's bar's place above the toolbar row (`dockReservation`).
    let dockReservation: CGFloat

    /// The bottom chrome with only the toolbar row: the key group, the padding above it, and the padding below
    /// it. The row is a fixed height (`GhosttyKeyboardChromeSizing.baselineHeight`, its buttons' own height and
    /// touch padding), so this holds from the first frame on, with no measurement to wait for and none that the
    /// composer's or the agent's bar's transitions could disturb.
    static func toolbarChromeHeight(_ layout: GhosttyPhoneChromeLayout) -> CGFloat {
        GhosttyKeyboardChromeSizing.baselineHeight + toolbarTopPadding + layout.bottomPadding
    }

    /// The space between the bottom chrome's top edge and its first row, the agent's bar or the toolbar's.
    static let toolbarTopPadding: CGFloat = 4

    /// The agent's bar's place: its fixed height (`AgentDockView.height`) wherever a bar can show, whether it shows
    /// now or not (it goes under the voice screen and when swiped away during a conversation), so the terminal
    /// never resizes as it comes and goes; nothing where none can, as when the SDK widget stands in for it.
    static func dockReservation(canShowDock: Bool) -> CGFloat {
        canShowDock ? AgentDockView.height : 0
    }

    /// The height the agent's bar's place takes in the bottom chrome: its reservation, except in landscape with the
    /// keyboard up, where the keyboard leaves the terminal a few rows and the bar riding on it would cover the
    /// cursor's. There it folds away until the keyboard goes down. The reservation itself stays
    /// (`terminalBottomInset`), so tmux's rows don't change as it folds.
    static func dockPlaceHeight(
        reservation: CGFloat, layout: GhosttyPhoneChromeLayout, keyboardOverlap: CGFloat
    ) -> CGFloat {
        layout.isLandscape && keyboardOverlap > 0 ? 0 : reservation
    }

    /// Points from the terminal's bottom edge down to the screen's: the agent's bar's place, the toolbar row and
    /// the home indicator's inset, none of which any keyboard or composer changes.
    var terminalBottomInset: CGFloat {
        toolbarChromeHeight + dockReservation + homeIndicatorHeight
    }

    /// The cover a screen hands its panes: its own while it is in front, none behind. Every open session's screen
    /// stays laid out; one behind the front one hears no keyboard, so what it last worked out can be stale, and it
    /// works it out again (`GhosttyKeyboardFrameTracker`) when it comes to the front.
    static func paneCover(_ coverHeight: CGFloat, isSelected: Bool) -> CGFloat {
        isSelected ? coverHeight : 0
    }

    /// How far the keyboard and the composer cover the terminal, up from its bottom edge: the keyboard (or the home
    /// indicator's inset while it is down) and the chrome riding on it, less what the terminal leaves below itself.
    /// 0 with only the toolbar and the agent's bar there.
    var coverHeight: CGFloat {
        max(0, max(softwareKeyboardOverlapHeight, homeIndicatorHeight) + bottomChromeHeight - terminalBottomInset)
    }

    /// Where a wide terminal's position bar runs, in points from the terminal's bottom edge down to the bar's
    /// bottom edge (negative is above it), at the screen's foot like iOS's own scroll indicators, never over the
    /// terminal's rows: along the keyboard's top edge while one is up, the bottom of what the screen shows, under
    /// the composer or the toolbar; else in the home indicator's inset, under the toolbar and over the home
    /// indicator's own bar, or just off the screen's bottom edge where there is no home indicator.
    var positionBarBottom: CGFloat {
        if softwareKeyboardOverlapHeight > 0 {
            return terminalBottomInset - softwareKeyboardOverlapHeight - Self.positionBarKeyboardGap
        }
        return terminalBottomInset - Self.positionBarFootMargin(homeIndicatorHeight: homeIndicatorHeight)
    }

    /// The gap between the position bar and the keyboard's top edge: none, as the toolbar's keys stand 2 points
    /// above it with the keyboard up, the bar's height.
    static let positionBarKeyboardGap: CGFloat = 0

    /// The position bar's bottom edge above the screen's: over the home indicator's own bar, which stands about 8
    /// points up and 5 tall, by the same again; 4 points where there is no home indicator.
    static func positionBarFootMargin(homeIndicatorHeight: CGFloat) -> CGFloat {
        homeIndicatorHeight > 0 ? max(4, homeIndicatorHeight - 13) : 4
    }

    /// What covers the terminal for a full-screen program's rows (`TmuxScreenModel.noteBottomCover`): the cover
    /// less the agent's bar's clear top margin when the bar rides on the chrome's top, as it does with the keyboard
    /// up. A program's rows end `toolbarTopPadding` below the chrome's top edge (`TmuxClientSizePolicy.altRows`); the
    /// bar's glass starts its `AgentDockView.verticalMargin` below it, so the rows may reach that far. Before iOS 26
    /// the keyboard is shorter and that margin held a whole row.
    var programCover: CGFloat {
        let carriesDock = dockReservation > 0 && bottomChromeHeight >= toolbarChromeHeight + dockReservation - 0.5
        let margin = carriesDock ? max(0, AgentDockView.verticalMargin - Self.toolbarTopPadding) : 0
        return max(0, coverHeight - margin)
    }
}
