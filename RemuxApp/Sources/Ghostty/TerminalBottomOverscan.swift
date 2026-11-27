import CoreGraphics
import Foundation

/// How far the toolbar covers the bottom of the terminal. Bottom panes draw that many extra rows past
/// tmux's grid, under the toolbar: blank while at the bottom, so the prompt rests above the toolbar, and
/// history while scrolled back. tmux never sees these rows.
@MainActor
enum TerminalBottomOverscan {
    static let didChange = Notification.Name("TerminalBottomOverscan.didChange")
    /// The most rows drawn under the toolbar, so a tall keyboard doesn't ask for a screenful.
    static let maximumRows: UInt16 = 12

    /// Points from the terminal's bottom edge to the screen's bottom edge.
    static var points: CGFloat = 0 {
        didSet {
            guard points != oldValue else { return }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static func rows(cellHeight: CGFloat) -> UInt16 {
        guard points > 0, cellHeight.isFinite, cellHeight > 0 else { return 0 }
        return min(maximumRows, UInt16((points / cellHeight).rounded(.up)))
    }
}
