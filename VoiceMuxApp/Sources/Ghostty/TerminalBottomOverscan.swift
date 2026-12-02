import CoreGraphics
import Foundation
import SwiftUI
import UIKit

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

    /// The live terminal's viewport, which takes the touches that land on the toolbar's empty space over the
    /// rows drawn under it (`TerminalBottomOverscanTouchForwarder`).
    static weak var touchTarget: UIView?

    static func rows(cellHeight: CGFloat) -> UInt16 {
        guard points > 0, cellHeight.isFinite, cellHeight > 0 else { return 0 }
        return min(maximumRows, UInt16((points / cellHeight).rounded(.up)))
    }
}

/// How far the status bar and the top bar cover the top of the terminal. The terminal's top edge sits just below
/// them, so tmux's first row starts in view. Top panes draw that many extra rows above tmux's grid, under the bars:
/// history while there is any above the screen, blank otherwise. tmux never sees these rows.
@MainActor
enum TerminalTopOverscan {
    static let didChange = Notification.Name("TerminalTopOverscan.didChange")
    /// The most rows drawn under the top bars.
    nonisolated static let maximumRows: UInt16 = 9
    /// Blank rows left between the top bar and tmux's first row, so the first row doesn't crowd the bar.
    nonisolated static let gapRows: CGFloat = 1

    /// Points from the terminal's top edge to the screen's top edge.
    static var points: CGFloat = 0 {
        didSet {
            guard points != oldValue else { return }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// From the screen's top edge to tmux's first row: the status bar's safe area, the top bar below it, and
    /// `gapRows` rows of `cellHeight` below that.
    static func points(safeAreaTop: CGFloat, topChromeHeight: CGFloat, cellHeight: CGFloat) -> CGFloat {
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        return clean(safeAreaTop) + clean(topChromeHeight) + gapRows * clean(cellHeight)
    }

    /// Whole rows that cover `points`, rounded up so no part of the bars shows the background.
    static func rows(cellHeight: CGFloat) -> UInt16 {
        rows(points: points, cellHeight: cellHeight)
    }

    nonisolated static func rows(points: CGFloat, cellHeight: CGFloat) -> UInt16 {
        guard points > 0, points.isFinite, cellHeight.isFinite, cellHeight > 0 else { return 0 }
        return min(maximumRows, UInt16((points / cellHeight).rounded(.up)))
    }
}

/// Behind the toolbar, where the terminal draws on: a touch no control takes goes to the terminal beneath,
/// so a swipe that starts beside the toolbar's buttons scrolls the terminal as it would anywhere above them.
struct TerminalBottomOverscanTouchForwarder: UIViewRepresentable {
    func makeUIView(context: Context) -> ForwardingView {
        let view = ForwardingView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: ForwardingView, context: Context) {}

    final class ForwardingView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard self.point(inside: point, with: event),
                  let target = TerminalBottomOverscan.touchTarget,
                  target.window === window, !target.isHidden, target.isUserInteractionEnabled
            else { return nil }
            return target.hitTest(convert(point, to: target), with: event)
        }
    }
}
