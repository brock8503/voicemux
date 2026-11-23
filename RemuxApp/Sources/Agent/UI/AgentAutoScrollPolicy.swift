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
}
