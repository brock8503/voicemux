import Foundation

/// The user's finger on a pane's scroll: down, moving or still, and whether the scroll coasts after it lifted.
struct GhosttyFingerState: Equatable {
    static let lifted = GhosttyFingerState(touching: false, coasting: false)

    let touching: Bool
    let coasting: Bool
}

/// What a pane showed as a full clear reached main, for `pane.cleared`: counts only, never the rows' text.
struct GhosttyClearScene: Equatable {
    static let offScreen = GhosttyClearScene(finger: .lifted, liveRowsUp: "none", shownRowsUp: "none")

    let finger: GhosttyFingerState
    /// Rows above the bottom of the live viewport, as main last read it.
    let liveRowsUp: String
    /// Rows above the bottom of the frame on screen (`shownFrameScrollState`), "none" when the kit sent none.
    let shownRowsUp: String
}

extension TerminalPaneRenderer {
    /// Read before the clear's hold, so the log tells a finger down from one at rest and a frame drawn at the bottom
    /// from one drawn in the history.
    func clearScene() -> GhosttyClearScene {
        guard let managedSurface else { return .offScreen }
        let shown = managedSurface.shownFrameScrollState
        return GhosttyClearScene(
            finger: managedSurface.readFingerState?() ?? .lifted,
            liveRowsUp: "\(managedSurface.scrollState.rowsAboveBottom)",
            shownRowsUp: shown.map { "\($0.rowsAboveBottom)" } ?? "none"
        )
    }
}
