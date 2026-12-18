import Foundation

enum GhosttyComposerGrabberAction: Equatable {
    case showKeyboard
    case hideKeyboard
    case closeComposer
}

/// What the grabber above the compose bar offers: the first drag down hides the software keyboard, the next
/// closes the composer. A composer with nothing to close (the agent's) only hides the keyboard. A swipe up, on
/// the grabber or the composer's text, brings the keyboard back while it is down.
struct GhosttyComposerGrabber: Equatable {
    let closesComposer: Bool
    /// False while the composer must stay open (a message is sending), so the grabber can only hide the keyboard.
    let isCloseAllowed: Bool
    let isSoftwareKeyboardVisible: Bool
    let isDictationActive: Bool
    let isKeyboardDismissalActive: Bool

    /// Dictation keeps the composer open: the grabber then only hides the keyboard.
    private var canClose: Bool { closesComposer && isCloseAllowed && !isDictationActive }

    /// The action a drag performs, or nil when the grabber has none to give.
    private var action: GhosttyComposerGrabberAction? {
        if isSoftwareKeyboardVisible { return .hideKeyboard }
        return canClose ? .closeComposer : nil
    }

    var isShown: Bool {
        action != nil
    }

    /// Inert while the keyboard is already on its way down, so one drag can't also close.
    var dragAction: GhosttyComposerGrabberAction? {
        guard isShown, !isKeyboardDismissalActive else { return nil }
        return action
    }

    /// What a swipe up does: shows the keyboard while it is down and the composer takes input. With the
    /// keyboard up, nothing. Not tied to `isShown`, since the text area takes the swipe as well, and the agent's
    /// composer shows no grabber with the keyboard down.
    var swipeUpAction: GhosttyComposerGrabberAction? {
        guard !isSoftwareKeyboardVisible, !isDictationActive, isCloseAllowed, !isKeyboardDismissalActive else {
            return nil
        }
        return .showKeyboard
    }

    var hint: String {
        action == .closeComposer ? "Drag down to close" : "Drag down to hide keyboard"
    }

    var accessibilityActions: [GhosttyComposerGrabberAction] {
        guard isShown else { return [] }
        var actions: [GhosttyComposerGrabberAction] = []
        if let swipeUpAction { actions.append(swipeUpAction) }
        if isSoftwareKeyboardVisible { actions.append(.hideKeyboard) }
        if canClose { actions.append(.closeComposer) }
        return actions
    }
}
