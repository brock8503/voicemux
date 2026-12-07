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

    /// Whether a drag has pulled the drawer's top to `top`, below `typingTop`, the highest it has stood while its
    /// composer had the keyboard, far enough that the keyboard should go. iOS 26 drops the keyboard itself as the
    /// sheet is dragged; iOS 18 keeps it, and with the drawer's height its only detent, a release under it closes
    /// the drawer. With the keyboard gone the drag settles at the drawer's height, as on iOS 26.
    static func dropsKeyboard(top: CGFloat, typingTop: CGFloat?) -> Bool {
        guard let typingTop else { return false }
        return top > typingTop + typingDragSlack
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
