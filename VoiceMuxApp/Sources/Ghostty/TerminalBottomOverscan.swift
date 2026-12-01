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
