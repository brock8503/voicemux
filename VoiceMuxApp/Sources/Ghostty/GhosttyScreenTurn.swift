import SwiftUI
import UIKit

/// The screen's turn under way, as its transition coordinator: UIKit hands a size transition's coordinator only to
/// `viewWillTransition(to:with:)`, never to a view or to `transitionCoordinator`, so a view controller placed behind
/// the terminal (`GhosttyScreenTurnObserver`) keeps it here until the transition completes. A pane's held picture keeps
/// the window from before the turn until then (`GhosttyHeldPictureWindowKeeper`).
@MainActor
enum GhosttyScreenTurn {
    private(set) static var coordinator: UIViewControllerTransitionCoordinator?

    static func began(_ coordinator: UIViewControllerTransitionCoordinator) {
        Self.coordinator = coordinator
        coordinator.animate(alongsideTransition: nil) { _ in
            if Self.coordinator === coordinator { Self.coordinator = nil }
        }
    }
}

/// Behind the terminal: hears the screen's turns (`GhosttyScreenTurn`), drawing and taking no touches.
struct GhosttyScreenTurnObserver: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
        }

        override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
            super.viewWillTransition(to: size, with: coordinator)
            GhosttyScreenTurn.began(coordinator)
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}
}
