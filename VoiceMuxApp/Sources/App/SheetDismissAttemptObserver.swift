import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension View {
    /// Runs `action` when someone pulls down this sheet while `interactiveDismissDisabled` holds it, so the sheet can
    /// ask what to do, as iOS's own forms do. SwiftUI only reports dismissals that happen.
    func onSheetDismissAttempt(_ action: @escaping () -> Void) -> some View {
        background(SheetDismissAttemptObserver(action: action))
    }
}

/// UIKit tells a sheet's presentation controller delegate about a refused pull. SwiftUI owns that delegate, so the
/// observer puts a proxy in front of it that reports the attempt and passes every other call on, which keeps SwiftUI's
/// own handling, such as running the sheet's `onDismiss`.
private struct SheetDismissAttemptObserver: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Observer {
        Observer(action: action)
    }

    func updateUIViewController(_ observer: Observer, context: Context) {
        observer.action = action
    }

    final class Observer: UIViewController {
        var action: () -> Void
        /// The presentation controller holds its delegate weakly.
        private var proxy: DismissAttemptProxy?

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // The sheet's presentation controller belongs to the outermost controller of its content.
            var root: UIViewController = self
            while let parent = root.parent {
                root = parent
            }
            guard let presentation = root.presentationController,
                  !(presentation.delegate is DismissAttemptProxy)
            else { return }
            let proxy = DismissAttemptProxy(forwardingTo: presentation.delegate) { [weak self] in
                self?.action()
            }
            presentation.delegate = proxy
            self.proxy = proxy
        }
    }

    final class DismissAttemptProxy: NSObject, UIAdaptivePresentationControllerDelegate {
        /// Set once, in init. The Objective-C overrides below read it outside the main actor's view, and a weak
        /// reference is safe to read from any thread.
        nonisolated(unsafe) private weak var forwardee: (any UIAdaptivePresentationControllerDelegate)?
        private let onAttempt: () -> Void

        init(forwardingTo forwardee: (any UIAdaptivePresentationControllerDelegate)?, onAttempt: @escaping () -> Void) {
            self.forwardee = forwardee
            self.onAttempt = onAttempt
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt()
            forwardee?.presentationControllerDidAttemptToDismiss?(presentationController)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || forwardee?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            forwardee?.responds(to: selector) == true ? forwardee : super.forwardingTarget(for: selector)
        }
    }
}
