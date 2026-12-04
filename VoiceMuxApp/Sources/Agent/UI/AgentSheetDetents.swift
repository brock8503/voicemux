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
