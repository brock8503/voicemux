import Foundation

/// How a new conversation carries on the one before it: the divider across the transcript, and the first words of
/// what the new conversation is told of the old one's latest messages.
struct AgentCarryOn: Equatable, Sendable {
    let divider: String
    let introduction: String

    /// Voice started from a live text conversation.
    static let switchedToVoice = AgentCarryOn(
        divider: "Switched to voice", introduction: "The user switched from text to voice."
    )
}
