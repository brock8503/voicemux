import SwiftUI

/// The agent's sheet has two heights: the drawer at `.medium` and the voice screen at `.large`. This maps the
/// sheet's height and the session's presentation onto each other, so a drag changes the presentation and a
/// presentation change moves the sheet, and both settle in one pass: a detent that already matches the
/// presentation changes nothing.
enum AgentSheetDetents {
    /// What a drag to a detent asks for.
    enum Change: Equatable {
        case none
        case present(AgentPresentation)
        /// Dragging the text drawer up to full height starts voice, as the orb does.
        case startVoice
    }

    /// Both heights; only the drawer's while its composer has the keyboard, so a drag can't reach voice; only
    /// voice's where nothing behind hosts the drawer.
    static func detents(isDrawerAvailable: Bool, isComposerFocused: Bool) -> Set<PresentationDetent> {
        guard isDrawerAvailable else { return [.large] }
        return isComposerFocused ? [.medium] : [.medium, .large]
    }

    /// How far a drag pulls the typing drawer down from its highest before the keyboard goes, in points.
    static let typingDragSlack: CGFloat = 24

    /// Whether a keyboard frame ending at `endFrame` is on a screen of `screen`: shown, not going.
    static func isKeyboardShown(endFrame: CGRect?, screen: CGSize) -> Bool {
        guard let endFrame else { return false }
        return endFrame.minY < screen.height && endFrame.height > 0
    }

    /// Whether a move of the typing drawer's top can be a drag that drops the keyboard: only once the composer's own
    /// keyboard is up and still. The composer reports focus before the keyboard reaches it, and opening the drawer
    /// over the terminal's keyboard moves the sheet while that keyboard is handed over; on iOS 18 that read as a
    /// drag, and the keyboard it dropped could be the composer's, which docked the drawer as it opened.
    static func followsTypingDrag(isComposerFocused: Bool, hasComposerKeyboard: Bool, isKeyboardMoving: Bool) -> Bool {
        isComposerFocused && hasComposerKeyboard && !isKeyboardMoving
    }

    /// The highest the drawer's top has stood while its composer had the keyboard, and the size of the screen it
    /// stood in.
    struct TypingTop: Equatable {
        var top: CGFloat
        var screen: CGSize
    }

    /// The drawer's top moving to `top` on a screen of `screen`, from `typingTop`: the highest it has now stood, and
    /// whether a drag has pulled it far enough below that for the keyboard to go. iOS 26 drops the keyboard itself
    /// as the sheet is dragged; iOS 18 keeps it, and with the drawer's height its only detent, a release under it
    /// closes the drawer. With the keyboard gone the drag settles at the drawer's height, as on iOS 26. Turning
    /// the phone moves the top with no drag, so a top on a screen of another size is where the drawer stands from
    /// then on.
    static func follow(
        top: CGFloat, screen: CGSize, typingTop: TypingTop?
    ) -> (typingTop: TypingTop?, dropsKeyboard: Bool) {
        guard let typingTop, typingTop.screen == screen, top >= typingTop.top else {
            return (TypingTop(top: top, screen: screen), false)
        }
        if top > typingTop.top + typingDragSlack { return (nil, true) }
        return (typingTop, false)
    }

    /// Whether the typing drawer is held through a drag that drops its keyboard: before iOS 26. iOS 26 drops the
    /// keyboard itself and settles a drag partway at the drawer's height, and closes it on a drag all the way down.
    /// iOS 18 measures the release from the keyboard's lifted height, so any drag closed it, partway or not; held,
    /// the first drag drops the keyboard and the drawer stays, and the next one can close it.
    static var holdsTypingDrawer: Bool {
        if #available(iOS 26, *) { return false }
        return true
    }

    /// How long the sheet stands still before a drag that dropped the keyboard has ended.
    static let typingDragRest: Duration = .milliseconds(300)

    /// The height a presentation shows at; nil when the agent isn't in the sheet.
    static func detent(for presentation: AgentPresentation) -> PresentationDetent? {
        switch presentation {
        case .expanded: .medium
        case .voice: .large
        case .hidden, .docked: nil
        }
    }

    /// What the sheet reaching `detent` does, from `presentation`. `isLive` is whether the conversation is
    /// connecting or live.
    static func change(
        to detent: PresentationDetent,
        presentation: AgentPresentation,
        mode: AgentMode,
        isLive: Bool,
        isComposerFocused: Bool
    ) -> Change {
        guard detent != self.detent(for: presentation) else { return .none }
        switch (detent, presentation) {
        case (.large, .expanded):
            if isComposerFocused { return .none }
            return mode == .voice && isLive ? .present(.voice) : .startVoice
        case (.medium, .voice):
            return .present(.expanded)
        default:
            return .none
        }
    }

    /// Where VoiceOver's escape takes the agent, one level down as a swipe: voice to the drawer where one is
    /// hosted, else to the dock; the drawer to the dock. Nil when the agent isn't in the sheet.
    static func escape(from presentation: AgentPresentation, isDrawerAvailable: Bool) -> AgentPresentation? {
        switch presentation {
        case .voice: isDrawerAvailable ? .expanded : .docked
        case .expanded: .docked
        case .hidden, .docked: nil
        }
    }
}
