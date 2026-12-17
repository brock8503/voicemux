import UIKit

/// A pane switch's hold over the arriving pane (`GhosttyPaneSwitchHold`).
extension GhosttyManagedSurface {
    /// Holds a frame over this pane, arriving in a switch from `leaving` to show at `frame`, while tmux resizes it
    /// and it redraws. `leavingRise` is where the pane left showed its frame: a frame held in its place sits there.
    func beginSwitchHold(
        toShowAt frame: GhosttyTerminalGridRect, leaving: GhosttyManagedSurface, leavingRise: CGFloat
    ) {
        let widens = switchWidens(toShowAt: frame)
        let hold = GhosttyPaneSwitchHold.choose(
            resizes: switchHolds(toShowAt: frame), widens: widens,
            kept: keptFrame(toShowAt: frame), own: ownFrameForSwitch()
        )
        switch hold {
        case .none:
            break
        case .kept(let kept):
            beginRedrawSettle(.paneSwitch, heldFrame: .kept, widens: widens) { kept }
        case .own(let own):
            beginRedrawSettle(.paneSwitch, heldFrame: .kept, heldFrameRise: leavingRise, widens: widens) { own }
        case .leaving, .leavingUntilFirstRows:
            // The pane left's frame is its whole surface: it sits where that pane showed it, its travel and all,
            // not at the arriving pane's travel, which stays as it was under the hold.
            beginRedrawSettle(.paneSwitch, heldFrame: .leaving, heldFrameRise: leavingRise, widens: widens) {
                leaving.currentFrame()
            }
            if case .leavingUntilFirstRows = hold { awaitSwitchFirstRows() }
        }
    }

    /// Whether a switch that shows the pane at `frame` holds a frame over it: unless the pane already
    /// has that size, tmux resizes it for the switch, and its rows show at the old size until the resize, and its
    /// program's reprint, if any, come. At that size already, nothing is coming, and the pane shows as it is.
    func switchHolds(toShowAt frame: GhosttyTerminalGridRect) -> Bool {
        guard let tmuxCells else { return true }
        return tmuxCells.columns != frame.columns || tmuxCells.rows != frame.rows
    }

    /// Whether a switch that shows the pane at `frame` waits for tmux to widen it: a zoomed window's hidden pane keeps
    /// its split width until tmux's answer to the switch, and a program that wraps its own rows (Ink) draws them again
    /// only once it has the width.
    func switchWidens(toShowAt frame: GhosttyTerminalGridRect) -> Bool {
        tmuxCells.map { $0.columns < frame.columns } ?? false
    }

    /// A switch's hold over a pane that never drew waits for its first rows (`noteSwitchFirstRowsDrawn`).
    var awaitsSwitchFirstRows: Bool { redrawSettle.awaitsFirstRows }

    /// The pane's own last screen for a switch back to it, as it hid (`frameAsHidden`) or as its layer still shows
    /// it; nil for a pane that never drew.
    func ownFrameForSwitch() -> CGImage? {
        if let frameAsHidden { return frameAsHidden }
        guard let frame = drawnLayerFrame() else { return nil }
        return try? frame.image()
    }

    /// The pane showed a frame: during a switch's hold over a pane that never drew, its first rows end the hold.
    func noteSwitchFirstRowsDrawn() {
        guard awaitsSwitchFirstRows, drawnLayerFrame() != nil else { return }
        endRedrawSettleForFirstRows()
    }

    /// The renderer layer's frame, when it has rows and the renderer drew it. A layer whose swap chain was released
    /// (a hidden pane's) still has its rows, but reads as zeros, so its pixels are checked.
    private func drawnLayerFrame() -> GhosttyIOSurfaceFrame? {
        guard let layer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer), layer.contents != nil,
              let data = layer.value(forKey: GhosttyFrameRows.layerKey) as? Data,
              let rows = try? GhosttyFrameRows(data), (rows.contentBottom ?? 0) > 0,
              let frame = try? GhosttyIOSurfaceFrame.read(from: layer), frame.hasPixels
        else { return nil }
        return frame
    }
}
