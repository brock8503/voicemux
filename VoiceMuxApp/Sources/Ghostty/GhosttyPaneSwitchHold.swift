import CoreGraphics

/// What a pane switch in a zoomed window shows over the arriving pane while tmux resizes it and it redraws.
///
/// The pane-switch matrix (2026-12-16) timed four ways of choosing: holding the pane left's frame over every switch
/// showed the old pane up to 165 ms after the menu closed, and showing the arriving pane before it had drawn showed
/// the empty background for 100 to 400 ms. The arriving pane's own last screen is what the user switched to, so it
/// shows at once; only a pane that never drew falls back to the pane left's frame, and only until its first rows. A
/// switch that widens the pane is the exception: its own screen and first rows are at the split width, so the pane
/// left's frame holds until tmux's resize and the reprint, as before the matrix.
enum GhosttyPaneSwitchHold {
    /// A pane already at the size it shows at (a window's switch) isn't resized, and shows at once. The pane left is
    /// hidden by tmux's window change before the switch, so its frame would read as zeros anyway.
    case none
    /// A full-screen program's screen as it hid, at the size the pane shows at: the program's, while it reprints.
    case kept(CGImage)
    /// The arriving pane's own last screen.
    case own(CGImage)
    /// The pane left's frame, over a pane that never drew, until the arriving pane's first rows.
    case leavingUntilFirstRows
    /// The pane left's frame, over a pane tmux widens for the switch, until its resize and reprint.
    case leaving

    /// `resizes`: tmux resizes the arriving pane for the switch; `widens`: it widens it, from the split width its
    /// own screen was drawn at. `kept` and `own` are read only when needed: each reads a surface's pixels.
    static func choose(
        resizes: Bool, widens: Bool, kept: @autoclosure () -> CGImage?, own: @autoclosure () -> CGImage?
    ) -> Self {
        guard resizes else { return .none }
        if let kept = kept() { return .kept(kept) }
        if widens { return .leaving }
        if let own = own() { return .own(own) }
        return .leavingUntilFirstRows
    }
}
