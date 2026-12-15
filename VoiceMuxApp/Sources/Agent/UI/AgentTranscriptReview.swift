import Foundation

/// One "Tap to review" of a card, waiting for the card to be measured (`AgentTranscriptView.settleReview`). Each
/// review is its own, so the 1.5 s limit on one never ends a later review of the same card early.
struct AgentTranscriptReview: Equatable {
    let cardID: String
    let token = UUID()
}
