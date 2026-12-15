import Foundation

extension GhosttyTerminalPresentationProjector {
    /// While the timer tries a server that can't be reached (`UnreachableRetryTimer`), the card stays up over the
    /// new connection's opening states, until the try connects or fails.
    static func retryingCardOverlay(
        _ overlay: GhosttyTerminalStatusOverlayProjection,
        retryingCard: TerminalDisconnectReason?
    ) -> GhosttyTerminalStatusOverlayProjection {
        guard let retryingCard else { return overlay }
        switch overlay {
        case .ready, .failed:
            return overlay
        default:
            return .failed(message: retryingCard.message, reason: retryingCard)
        }
    }
}
