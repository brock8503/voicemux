import CoreGraphics

/// What covers the bottom of the terminal. tmux's rows come from the terminal laid out above the toolbar row
/// alone (`toolbarChromeHeight`); the keyboard, the composer and the agent's bar don't shrink it, they cover it,
/// so bringing them up or down never sends tmux a client size.
struct GhosttyTerminalCoverModel: Equatable {
    /// How far the software keyboard reaches up from the screen's bottom edge, 0 once it is hidden. It counts
    /// whoever owns the keyboard, the terminal or the composer, and while a dismissal the terminal asked for is
    /// still on screen: the keyboard mode says what the terminal wants, not what covers it.
    let softwareKeyboardOverlapHeight: CGFloat
    /// The whole bottom chrome as laid out: the agent's bar, the toolbar row or the composer in its place, and
    /// their padding.
    let bottomChromeHeight: CGFloat
    /// The window's own bottom inset, the home indicator's, under the chrome while no keyboard is up.
    let homeIndicatorHeight: CGFloat

    /// The bottom chrome with only the toolbar row: the key group, the padding above it, and the padding below
    /// it. The row is a fixed height (`GhosttyKeyboardChromeSizing.baselineHeight`, its buttons' own height and
    /// touch padding), so this holds from the first frame on, with no measurement to wait for and none that the
    /// composer's or the agent's bar's transitions could disturb.
    static func toolbarChromeHeight(_ layout: GhosttyPhoneChromeLayout) -> CGFloat {
        GhosttyKeyboardChromeSizing.baselineHeight + toolbarTopPadding + layout.bottomPadding
    }

    /// The space between the bottom chrome's top edge and its first row, the agent's bar or the toolbar's.
    static let toolbarTopPadding: CGFloat = 4

    /// Points from the screen's bottom edge, where the terminal's drawing ends, up to the top of the bottom
    /// chrome: the keyboard (or the home indicator's inset while it is down) and the chrome riding on it.
    var coverHeight: CGFloat {
        max(softwareKeyboardOverlapHeight, homeIndicatorHeight) + bottomChromeHeight
    }
}
