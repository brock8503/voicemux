import Combine
import SwiftUI
import UIKit

/// What a session's terminal carries from one runtime to the next across a reconnect: the last screen it drew.
/// The root keeps one per session, since a reconnect replaces the screen along with its runtime.
@MainActor
final class GhosttyReconnectCarryover: ObservableObject {
    /// The terminal area's placeholder in the window, which the last screen is taken from.
    fileprivate weak var anchor: UIView?
    /// The last screen, shown dimmed under the reconnecting status until the new runtime draws.
    @Published private(set) var frozenFrame: UIView?

    var hasFrozenFrame: Bool { frozenFrame != nil }

    /// Takes the terminal area as it is on screen now. Keeps the screen already taken if the terminal isn't
    /// on screen, as when a reconnect follows another before the first drew.
    func freeze() {
        guard let anchor, let window = anchor.window, anchor.bounds.width > 0, anchor.bounds.height > 0 else {
            return
        }
        let rect = anchor.convert(anchor.bounds, to: window)
        guard let snapshot = window.resizableSnapshotView(
            from: rect,
            afterScreenUpdates: false,
            withCapInsets: .zero
        ) else {
            return
        }
        frozenFrame = snapshot
    }

    func thaw() {
        guard frozenFrame != nil else { return }
        frozenFrame = nil
    }
}

/// Marks the terminal area for `GhosttyReconnectCarryover.freeze()`.
struct GhosttyReconnectFrameAnchor: UIViewRepresentable {
    let carryover: GhosttyReconnectCarryover

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        carryover.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        carryover.anchor = view
    }
}

/// The last screen, dimmed, under the reconnecting status.
struct GhosttyFrozenFrameView: UIViewRepresentable {
    let frame: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.isUserInteractionEnabled = false
        container.clipsToBounds = true
        container.alpha = 0.55
        install(frame, in: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard frame.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        install(frame, in: container)
    }

    private func install(_ frame: UIView, in container: UIView) {
        frame.frame = CGRect(origin: .zero, size: frame.bounds.size)
        frame.autoresizingMask = []
        container.addSubview(frame)
    }
}
