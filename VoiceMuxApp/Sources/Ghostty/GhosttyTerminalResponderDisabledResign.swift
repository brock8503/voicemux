import UIKit

/// Keeps the keyboard up through a short loss of terminal input, and lets it go only if input stays off.
///
/// A pane switch turns input off until the next pane's surface takes it: 19 to 232 ms on a phone, and 323 ms for a new
/// split on the simulator. Resigning in that gap hid the keyboard, and the keyboard then rose again under a hold of
/// about 400 ms. A keyboard the terminal no longer wants still goes at once; this is only for input that is off.
@MainActor
final class GhosttyTerminalResponderDisabledResign {
    /// How long input may stay off before the keyboard goes.
    var grace: Duration = .milliseconds(500)
    private var pending: Task<Void, Never>?

    /// Starts the wait, unless one is running: a switch's gap brings several updates.
    func schedule(for view: GhosttyTerminalResponderUIView) {
        guard pending == nil else { return }
        GhosttyRuntimeTrace.diagnostics("responder.reconcile resign deferred grace=\(grace)")
        pending = Task { @MainActor [weak self, weak view, grace] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled else { return }
            self?.pending = nil
            view?.resignIfInputStillOff()
        }
    }

    /// Input came back: the keyboard stays.
    func cancel() {
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        GhosttyRuntimeTrace.diagnostics("responder.reconcile resign kept")
    }
}

extension GhosttyTerminalResponderUIView {
    /// Resigns after the grace if input is still off; a responder that can't become first responder has input off.
    fileprivate func resignIfInputStillOff() {
        guard !canBecomeFirstResponder, isFirstResponder else { return }
        GhosttyRuntimeTrace.diagnostics("responder.reconcile resign disabled")
        _ = resignFirstResponder()
    }
}
