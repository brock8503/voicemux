import Observation
import SwiftUI
import UIKit

/// For a page pushed inside Settings that saves as it is left: how to close Settings when the page is left by a pull
/// on Settings' sheet.
@MainActor @Observable
final class SettingsPageLeaving {
    /// Closes Settings shown as a sheet; nil when Settings is pushed, where there is no sheet to pull.
    var closeSettings: (() -> Void)?
}

extension View {
    /// While `holds` is true, a pull on the sheet this view is shown in doesn't close it and runs `onPull` instead.
    /// A pushed page's `interactiveDismissDisabled` doesn't reach the sheet, and SwiftUI puts the sheet's
    /// `isModalInPresentation` back as it likes, so the refusal is the presentation delegate's.
    func holdingSheet(_ holds: Bool, onPull: @escaping () -> Void) -> some View {
        background(SheetHold(holds: holds, onPull: onPull))
    }
}

private struct SheetHold: UIViewControllerRepresentable {
    let holds: Bool
    let onPull: () -> Void

    func makeUIViewController(context: Context) -> Holder { Holder() }

    func updateUIViewController(_ holder: Holder, context: Context) {
        holder.onPull = onPull
        holder.holds = holds
    }

    final class Holder: UIViewController {
        var onPull: () -> Void = {}
        var holds = false {
            didSet { apply() }
        }
        /// In front of the sheet's delegate while the page holds it; the presentation holds its delegate weakly.
        private var proxy: HoldProxy?
        /// The sheet the proxy was put on, kept for letting go after the page has left the sheet.
        private weak var heldPresentation: UIPresentationController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            release()
        }

        /// The presentation of the sheet this page is in, if it is in one.
        private var presentation: UIPresentationController? {
            var root: UIViewController = self
            while let parent = root.parent {
                root = parent
            }
            return root.presentingViewController == nil ? nil : root.presentationController
        }

        private func apply() {
            guard holds else { return release() }
            guard proxy == nil, viewIfLoaded?.window != nil, let presentation else { return }
            let proxy = HoldProxy(forwardingTo: presentation.delegate) { [weak self] in
                self?.onPull()
            }
            presentation.delegate = proxy
            self.proxy = proxy
            heldPresentation = presentation
        }

        /// Lets go of the sheet. Another proxy may have been put in front of this one meanwhile (Settings' own, when
        /// its root reappears as this page is popped), so the proxy is also told to stop holding, and when it can't be
        /// taken out of the chain it is kept alive with the sheet: wherever it sits, it then passes every call on.
        private func release() {
            guard let proxy else { return }
            self.proxy = nil
            proxy.holds = false
            guard let presentation = heldPresentation else { return }
            if presentation.delegate === proxy {
                presentation.delegate = proxy.forwardee
            } else {
                let key = UnsafeRawPointer(Unmanaged.passUnretained(proxy).toOpaque())
                objc_setAssociatedObject(presentation, key, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
        }
    }

    /// While it holds, refuses the pull and reports it; every other call, and every call once let go, goes on to the
    /// delegate it stands in front of, so SwiftUI's own handling and Settings' are kept.
    final class HoldProxy: NSObject, UIAdaptivePresentationControllerDelegate {
        /// False once the page lets go.
        var holds = true
        /// Set once, in init. The Objective-C overrides below read it outside the main actor's view. Strong: a
        /// proxy put in front of this one may have taken the place of the one that kept the forwardee alive.
        nonisolated(unsafe) let forwardee: (any UIAdaptivePresentationControllerDelegate)?
        private let onPull: () -> Void

        init(forwardingTo forwardee: (any UIAdaptivePresentationControllerDelegate)?, onPull: @escaping () -> Void) {
            self.forwardee = forwardee
            self.onPull = onPull
        }

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            guard !holds else { return false }
            return forwardee?.presentationControllerShouldDismiss?(presentationController) ?? true
        }

        /// The page's pull, not Settings': Settings' own question isn't asked over it.
        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            guard !holds else { return onPull() }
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
