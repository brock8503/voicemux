import Foundation

/// Decides whether the transcript should jump to a newly arrived item.
struct AgentAutoScrollPolicy {
    /// Distance from the bottom, in points, that still counts as "at the bottom".
    static let nearBottomThreshold: CGFloat = 80

    /// Follow when the reader is already near the bottom or just sent the message; otherwise leave them
    /// where they are and let the UI show a "New messages" pill.
    static func shouldFollow(isNearBottom: Bool, newItemIsFromUser: Bool) -> Bool {
        isNearBottom || newItemIsFromUser
    }

    /// What a change to the transcript means for the reader.
    enum Arrival: Equatable {
        /// Nothing new is on screen: a change in place, or an agent reply with no text yet.
        case nothingNew
        /// Something new is on screen and the transcript goes to it.
        case follow
        /// Something new is on screen that the reader, scrolled up, hasn't seen: the pill comes up.
        case unseen
    }

    /// Whether `item` draws anything: an agent reply still empty (a streaming placeholder) doesn't.
    static func isShown(_ item: AgentTranscriptItem) -> Bool {
        if case .agent(_, let text, _) = item { return !text.isEmpty }
        return true
    }

    /// The ids of the items `transcript` draws.
    static func shownIDs(_ transcript: [AgentTranscriptItem]) -> [String] {
        transcript.filter(isShown).map(\.id)
    }

    /// Compares the items `transcript` draws with those already `seen`. A new one anywhere in the transcript,
    /// not only at its end, counts; one the user sent always follows.
    static func arrival(in transcript: [AgentTranscriptItem], seen: Set<String>, isFollowing: Bool) -> Arrival {
        let new = transcript.filter { isShown($0) && !seen.contains($0.id) }
        guard !new.isEmpty else { return .nothingNew }
        let isFromUser = new.contains { if case .user = $0 { true } else { false } }
        return shouldFollow(isNearBottom: isFollowing, newItemIsFromUser: isFromUser) ? .follow : .unseen
    }
}
