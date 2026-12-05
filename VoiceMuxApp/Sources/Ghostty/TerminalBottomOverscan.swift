import CoreGraphics
import Foundation
import SwiftUI
import UIKit

/// How far the toolbar and the agent's bar's place cover the bottom of the terminal. Bottom panes draw that many
/// extra rows past tmux's grid, under them: blank while at the bottom, so the prompt rests above them, and history
/// while scrolled back. tmux never sees these rows.
@MainActor
enum TerminalBottomOverscan {
    static let didChange = Notification.Name("TerminalBottomOverscan.didChange")
    /// The most rows drawn under the chrome: enough for the toolbar, the agent's bar's place and the home
    /// indicator's inset at the smallest font, so the rows reach the screen's bottom edge at every size.
    static let maximumRows: UInt16 = 32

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

/// How far the keyboard and the composer cover the terminal above its bottom edge (the top of the agent's bar's
/// place, or of the toolbar row where no bar can show): 0 with neither up. They cover the terminal rather than shrink it, so tmux's size never
/// changes for them; the panes they cover slide their rows up instead, far enough to keep the cursor in view
/// (`GhosttyPaneSlide`).
@MainActor
enum TerminalBottomCover {
    static let didChange = Notification.Name("TerminalBottomCover.didChange")

    static var points: CGFloat = 0 {
        didSet {
            guard points != oldValue else { return }
            changedAt = CACurrentMediaTime()
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// When `points` last changed (`CACurrentMediaTime`), for the slide's log line: how long after the screen saw
    /// the keyboard's end frame the pane slid.
    private(set) static var changedAt: TimeInterval = 0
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

    /// The screen's bottom edge, in points down from its top edge.
    static var screenBottom: CGFloat = 0 {
        didSet {
            guard screenBottom != oldValue else { return }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// Whole rows that cover `points` and the grid's shift, rounded up so no part of the bars shows the
    /// background.
    static func rows(cellHeight: CGFloat, scale: CGFloat) -> UInt16 {
        rows(points: points + gridShift(cellHeight: cellHeight, scale: scale), cellHeight: cellHeight)
    }

    /// How far below `points` tmux's first row sits, under a row: the grid moves down by what whole rows from the
    /// terminal's top edge leave short of the screen's bottom edge, so a row boundary meets that edge and no row
    /// is cut there. It depends only on the screen and the font, not on the keyboard or what is at the bottom.
    static func gridShift(cellHeight: CGFloat, scale: CGFloat) -> CGFloat {
        gridShift(screenBottom: screenBottom, terminalTop: points, cellHeight: cellHeight, scale: scale)
    }

    /// `gridShift` in whole device pixels, so the rows land on pixel boundaries and the remainder is exact.
    nonisolated static func gridShift(
        screenBottom: CGFloat,
        terminalTop: CGFloat,
        cellHeight: CGFloat,
        scale: CGFloat
    ) -> CGFloat {
        guard screenBottom.isFinite, terminalTop.isFinite, cellHeight.isFinite, scale.isFinite,
              cellHeight > 0, scale > 0, screenBottom > terminalTop
        else { return 0 }
        let cellPixels = (cellHeight * scale).rounded()
        guard cellPixels > 0 else { return 0 }
        let spanPixels = ((screenBottom - terminalTop) * scale).rounded()
        return spanPixels.truncatingRemainder(dividingBy: cellPixels) / scale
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
