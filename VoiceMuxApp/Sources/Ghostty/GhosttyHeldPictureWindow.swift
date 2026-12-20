import UIKit

/// The window a held picture is placed over (`GhosttyPaneScrollContainerView.placeHeldPicture`): its height and the
/// followed bottom the picture's rows end at, measured in a pane `paneSize` big against a screen whose bottom edge is
/// `screenBottom` (`TerminalTopOverscan.screenBottom`).
struct GhosttyHeldPictureWindow: Equatable {
    var paneSize: CGSize
    var screenBottom: CGFloat
    var height: CGFloat
    var followedBottom: CGFloat
}

/// Keeps a held picture's window from before a turn until the turn's transition completes. The turn lays the pane out
/// at the turned screen's size before its animation starts, and the animation's first frame draws that layout upright,
/// before any of the rotation: a portrait pane's held picture, placed over the landscape window, showed only the
/// landscape window's rows, blank below. Kept, the first frame shows the picture as it was, and the turned window is
/// taken when the transition completes (`GhosttyPaneScrollContainerView.heldPictureWindow`).
struct GhosttyHeldPictureWindowKeeper {
    private(set) var kept: GhosttyHeldPictureWindow?
    /// A turn's transition is under way: the window from before it keeps until it completes.
    private(set) var isTurning = false
    /// Finds the screen's turn transition under way, if any, and has it call the closure when it completes. Nil: the
    /// screen's turn (`GhosttyScreenTurn`, `GhosttyPaneScrollContainerView.awaitTurnEnd`).
    var turnTransition: ((@escaping () -> Void) -> Bool)?

    /// Whether a window measured now (`current`) has a screen bottom other than the kept one's, and is shorter: the
    /// screen turned to a shorter window, whose placement would cut the picture's rows. A taller one is taken at once:
    /// kept, the short window would leave the pane below it to the live surface, at rows far from the picture's.
    func screenMoved(_ current: GhosttyHeldPictureWindow) -> Bool {
        guard let kept, kept.screenBottom > 0 else { return false }
        return kept.screenBottom != current.screenBottom && current.height < kept.height
    }

    mutating func turnBegan() { isTurning = true }

    /// The turn's transition completed: the next window measured is taken, the turned screen's.
    mutating func turnEnded() {
        isTurning = false
        kept = nil
    }

    /// The window to place the held picture over, given the one measured now (`current`).
    mutating func window(for current: GhosttyHeldPictureWindow) -> GhosttyHeldPictureWindow {
        if isTurning, let kept, screenMoved(current) { return kept }
        kept = current
        return current
    }
}

extension GhosttyPaneScrollContainerView {
    /// The window the held picture goes over now (`GhosttyHeldPictureWindowKeeper`). A screen that moved inside a
    /// turn's transition keeps the window from before it until the transition completes.
    func heldPictureWindow() -> GhosttyHeldPictureWindow {
        let current = GhosttyHeldPictureWindow(
            paneSize: bounds.size, screenBottom: TerminalTopOverscan.screenBottom, height: scrollWindowHeight,
            followedBottom: followedBottom
        )
        if !heldPicture.window.isTurning, heldPicture.window.screenMoved(current) {
            let ended: () -> Void = { [weak self] in
                self?.heldPicture.window.turnEnded()
                self?.setNeedsLayout()
            }
            if heldPicture.window.turnTransition?(ended) ?? awaitTurnEnd(ended) { heldPicture.window.turnBegan() }
        }
        return heldPicture.window.window(for: current)
    }

    /// Has the screen's turn transition, if one is under way (`GhosttyScreenTurn`), slide the held picture to the
    /// turned window alongside the turn's animation, and call `ended` when it completes.
    private func awaitTurnEnd(_ ended: @escaping () -> Void) -> Bool {
        guard let coordinator = GhosttyScreenTurn.coordinator else { return false }
        coordinator.animate(alongsideTransition: { [weak self] context in
            self?.slideHeldPictureToTurnedWindow(
                duration: context.transitionDuration, curve: context.completionCurve
            )
        }, completion: { _ in ended() })
        return true
    }

    /// Takes the turned window, from the kept one, over the turn's animation: the held view and its picture move from
    /// where they are to where the layouts that follow put them (an animation with no end value follows the layer's).
    private func slideHeldPictureToTurnedWindow(duration: TimeInterval, curve: UIView.AnimationCurve) {
        let layers = [redrawSettleImageView.layer, redrawSettlePictureLayer]
        let before = layers.map { (position: $0.position, bounds: $0.bounds) }
        heldPicture.window.turnEnded()
        setNeedsLayout()
        layoutIfNeeded()
        let timing = CAMediaTimingFunction(name: curve == .linear ? .linear : .easeInEaseOut)
        for (layer, from) in zip(layers, before) {
            let values = [("position", NSValue(cgPoint: from.position)), ("bounds", NSValue(cgRect: from.bounds))]
            for (key, value) in values {
                let slide = CABasicAnimation(keyPath: key)
                slide.fromValue = value
                slide.duration = duration
                slide.timingFunction = timing
                layer.add(slide, forKey: "turn.\(key)")
            }
        }
    }
}
