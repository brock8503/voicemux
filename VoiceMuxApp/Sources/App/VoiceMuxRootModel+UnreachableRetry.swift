import Foundation

// The session on screen that can't reach its server is tried again by itself (`UnreachableRetryTimer`), while the
// app is in the foreground. The card keeps its Retry button.
extension VoiceMuxRootModel {
    /// Counts a failure to reach the server of the session on screen, or stops the count when it connects or
    /// fails another way. Connecting and reconnecting leave the count as it is.
    func followUnreachableRetry(
        after update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        let applied: TerminalRuntimeState
        switch outcome {
        case .applied(let next), .automaticReconnectSkipped(_, let next):
            applied = next
        case .missingSession, .staleInstance, .automaticReconnectStarted:
            return
        }
        switch applied {
        case .disconnected(let reason) where Self.isRetriedUnreachable(reason):
            // The try settled: the card it kept up gives way to the screen's own.
            Self.keepRetryingCard(nil, on: reconnectCarryovers[update.workspaceID])
            guard isUnreachableRetryOnScreen(update.workspaceID) else {
                unreachableRetry.stop(update.workspaceID)
                return
            }
            unreachableRetry.failed(update.workspaceID)
        case .connected, .disconnected:
            Self.keepRetryingCard(nil, on: reconnectCarryovers[update.workspaceID])
            unreachableRetry.stop(update.workspaceID)
        case .connecting, .reconnecting:
            break
        }
    }

    /// Sets the card `carryover` keeps up during a try, writing only a change: each write re-renders the screen.
    static func keepRetryingCard(_ card: TerminalDisconnectReason?, on carryover: GhosttyReconnectCarryover?) {
        guard let carryover, carryover.retryingCard != card else { return }
        carryover.retryingCard = card
    }

    /// The timer `unreachableRetry` holds: its try is `retryUnreachableSession(_:)`.
    func makeUnreachableRetryTimer() -> UnreachableRetryTimer {
        UnreachableRetryTimer(clock: dependencies.unreachableRetryClock) { [weak self] id in
            self?.retryUnreachableSession(id)
        }
    }

    /// The timer's try: session `id` reconnects if it's still on screen and still can't reach its server.
    func retryUnreachableSession(_ id: SavedWorkspace.ID) {
        guard isUnreachableRetryOnScreen(id),
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let reason = session.runtimeState.disconnectedReason, Self.isRetriedUnreachable(reason) else {
            unreachableRetry.stop(id)
            return
        }
        VoiceMuxLog.info(.reconnect, "unreachable.retry", ["session": VoiceMuxReconnectLog.sessionTag(id)])
        reconnectActiveSession(id, source: .unreachableRetry)
    }

    /// Offline, the network coming back reconnects instead (`networkBecameUsable`).
    private static func isRetriedUnreachable(_ reason: TerminalDisconnectReason) -> Bool {
        reason.kind == .serverUnreachable && !reason.isOffline
    }

    private func isUnreachableRetryOnScreen(_ id: SavedWorkspace.ID) -> Bool {
        connectionSetup == nil && state == .terminal(id) && (currentAppLifecyclePhase ?? .active) == .active
    }
}
