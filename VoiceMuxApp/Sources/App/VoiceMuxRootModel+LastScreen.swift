import Combine
import Foundation
import SwiftUI

// The last screen kept over a reconnect, until the new one is fitted and drawn.
extension VoiceMuxRootModel {
    func reconnectCarryover(for id: SavedWorkspace.ID) -> GhosttyReconnectCarryover {
        if let carryover = reconnectCarryovers[id] { return carryover }
        let carryover = GhosttyReconnectCarryover()
        reconnectCarryovers[id] = carryover
        return carryover
    }

    /// A session that was on screen keeps its last screen while it reconnects: the previous terminal itself, its
    /// connection shut, so it can still be scrolled, or a picture of it when there is no terminal to keep. A
    /// restart opens a new, empty
    /// session, and a session that never drew has nothing to keep. A reconnect that follows another keeps the
    /// screen the first one took.
    func keepLastScreen(
        of session: ActiveTerminalSession,
        reconnectingFrom source: TerminalReconnectSource
    ) {
        let carryover = reconnectCarryover(for: session.id)
        // A wait for an earlier reconnect's window to fit, or its veil, ends with this reconnect.
        carryover.fitWait += 1
        carryover.isAwaitingFit = false
        carryover.isFitVeiled = false
        // The timer's try keeps the card up until it settles; any other reconnect says it is reconnecting.
        Self.keepRetryingCard(
            source == .unreachableRetry ? session.runtimeState.disconnectedReason : nil, on: carryover
        )
        let decision = Self.lastScreenDecision(
            runtimeState: session.runtimeState,
            source: source,
            hasFrozenFrame: carryover.hasFrozenFrame
        )
        var fields = [
            ("session", VoiceMuxReconnectLog.sessionTag(session.id)),
            ("source", source.traceLabel),
            ("state", session.runtimeState.traceLabel),
            ("decision", "\(decision)"),
        ]
        switch decision {
        case .discard:
            // A restart's new, empty session has no use for the old screen, what was typed for it or where it was
            // panned.
            carryover.thaw()
            _ = carryover.takeHeldInput()
            carryover.horizontalPan.reset()
            carryover.forgetLocation()
        case .keep:
            fields.append(("kept", carryover.liveTerminal != nil ? "live" : carryover.hasFrozenFrame ? "snapshot" : "nothing"))
        case .freeze:
            // The terminal itself, still scrollable, when there is one to keep; otherwise a picture of it.
            if let kept = terminalRuntimes.first(where: { $0.key.workspaceID == session.id })?
                .value.keepScreenForReconnect() {
                carryover.keep(live: kept)
                fields.append(("kept", "live"))
            } else {
                fields.append(("kept", carryover.freeze().rawValue))
            }
        }
        reconnectLog.record("lastScreen", fields)
    }

    enum LastScreenDecision: Equatable {
        case discard
        case keep
        case freeze
    }

    static func lastScreenDecision(
        runtimeState: TerminalRuntimeState,
        source: TerminalReconnectSource,
        hasFrozenFrame: Bool
    ) -> LastScreenDecision {
        guard source != .restart else { return .discard }
        guard !hasFrozenFrame else { return .keep }
        let wasOnScreen = switch runtimeState {
        case .connected: true
        case .disconnected: source.isAutomatic
        case .connecting, .reconnecting: false
        }
        return wasOnScreen ? .freeze : .keep
    }

    /// The reconnected session's new screen has drawn its panes, so the last screen it kept can give way: once the
    /// window is back at this client's width (`thawLastScreenOnceFitted`), unless its kept scroll positions are
    /// still being carried over. Until then the last screen stays, so the user never sees an empty, opening screen.
    func handleReconnectedScreenDrawn(_ id: SavedWorkspace.ID) {
        if reconnectCarryovers[id]?.hasFrozenFrame == true {
            reconnectLog.record("screenDrawn", [("session", VoiceMuxReconnectLog.sessionTag(id))])
        }
        guard !carryKeptScrollPositions(id) else { return }
        thawLastScreenOnceFitted(id, reason: "screen_drawn")
    }

    /// The last screen gives way, but while another client holds the reconnected window wider than this one it
    /// stays until the window is back at this client's width and drawn there (`TmuxScreenFit`), so the user never
    /// sees it fitted small and redrawing. Past `TmuxScreenFit.limit` it gives way regardless, under a veil
    /// that says the window is still being fitted.
    private func thawLastScreenOnceFitted(_ id: SavedWorkspace.ID, reason: String) {
        guard let carryover = reconnectCarryovers[id], carryover.hasFrozenFrame,
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let runtime = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
        else {
            thawLastScreen(id, reason: reason)
            offerHeldInputIfSelected(id)
            return
        }
        carryover.fitWait += 1
        let wait = carryover.fitWait
        let pending = runtime.whenFitted { [weak self] in self?.finishAwaitingFit(id, wait: wait, timedOut: false) }
        // Only a window another client holds wider is waited for; a reconnect at this client's width gives way at
        // once, as it always has.
        guard pending == .wide else {
            thawLastScreen(id, reason: reason)
            offerHeldInputIfSelected(id)
            return
        }
        carryover.isAwaitingFit = true
        carryover.fadeOutOnThaw()
        reconnectLog.record("fitHeld", [("session", VoiceMuxReconnectLog.sessionTag(id)), ("reason", "wide")])
        VoiceMuxLog.info(.reconnect, "fit.held", ["reason": "wide"])
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: TmuxScreenFit.limit)
            self?.finishAwaitingFit(id, wait: wait, timedOut: true)
        }
    }

    /// The reconnected window fits, or the wait for it ran out: the last screen gives way. Run out, a veil stays
    /// over the window until it fits, or `TmuxScreenFit.veilLimit` passes.
    private func finishAwaitingFit(_ id: SavedWorkspace.ID, wait: Int, timedOut: Bool) {
        guard let carryover = reconnectCarryovers[id], carryover.fitWait == wait, carryover.isAwaitingFit else { return }
        carryover.isAwaitingFit = false
        if timedOut {
            let runtime = VoiceMuxActiveSessionCollection.session(id, in: activeSessions)
                .flatMap { terminalRuntimes[TerminalRuntimeAttemptKey(session: $0)] }
            let pending = runtime?.whenFitted { [weak self] in self?.endFitVeil(id, wait: wait, reason: "fitted") }
            let field = pending?.rawValue ?? "none"
            reconnectLog.record("fitTimeout", [("session", VoiceMuxReconnectLog.sessionTag(id)), ("reason", field)])
            VoiceMuxLog.info(.reconnect, "fit.timeout", ["reason": field])
            if pending != nil {
                carryover.isFitVeiled = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: TmuxScreenFit.veilLimit)
                    self?.endFitVeil(id, wait: wait, reason: "limit")
                }
            }
        } else {
            VoiceMuxLog.info(.reconnect, "fit.released", ["reason": "fitted"])
        }
        thawLastScreen(id, reason: timedOut ? "fit_timeout" : "fitted")
        offerHeldInputIfSelected(id)
    }

    /// The veil over a window still being fitted goes: it fits now, or it has been there long enough.
    private func endFitVeil(_ id: SavedWorkspace.ID, wait: Int, reason: String) {
        guard let carryover = reconnectCarryovers[id], carryover.fitWait == wait, carryover.isFitVeiled else { return }
        carryover.isFitVeiled = false
        VoiceMuxLog.info(.reconnect, "fit.veilEnded", ["reason": reason])
    }

    /// The new screen opens where the user had scrolled the kept terminal, in the same pass that drops the kept
    /// one, so it never shows the bottom first. Panes at the bottom, or no longer there, stay at the bottom.
    /// Returns true when a pane's place isn't settled yet (its history comes late, or its rows were found but are
    /// still moving): the kept one then stays until they are back and still for the stable window, or the hold on
    /// them ends (`GhosttyManagedSurface.heldAnchorLimit` at most), so the user never sees other lines first and
    /// then a jump.
    private func carryKeptScrollPositions(_ id: SavedWorkspace.ID) -> Bool {
        guard let carryover = reconnectCarryovers[id], let kept = carryover.liveTerminal else { return false }
        let positions = kept.scrollPositions()
        VoiceMuxLog.info(.reconnect, "anchor.carried", [
            "panes": positions.count,
            "scrolled": positions.values.filter { $0.position != .bottom }.count,
        ])
        guard let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              let runtime = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] else { return false }
        let awaiting = runtime.restoreScrollPositions(positions) { [weak self] settlement in
            self?.finishAwaitingAnchor(id, settlement: settlement)
        }
        guard awaiting else { return false }
        VoiceMuxLog.info(.reconnect, "anchor.awaiting", ["session": VoiceMuxReconnectLog.sessionTag(id)])
        carryover.isAwaitingAnchor = true
        Task { @MainActor [weak self] in
            // Past the hold's own limit and a last stable window, in case no change comes to end it.
            try? await Task.sleep(
                for: GhosttyManagedSurface.heldAnchorLimit + GhosttyManagedSurface.heldAnchorStableWindow
                    + .milliseconds(250)
            )
            self?.finishAwaitingAnchor(id, settlement: .released("limit"))
        }
        return true
    }

    /// The reconnected panes have their rows on screen, or stopped waiting for them: the kept screen gives way.
    private func finishAwaitingAnchor(_ id: SavedWorkspace.ID, settlement: GhosttyManagedSurface.AnchorSettlement) {
        guard let carryover = reconnectCarryovers[id], carryover.isAwaitingAnchor else { return }
        carryover.isAwaitingAnchor = false
        let reason = switch settlement {
        case .found: "anchor_found"
        case .released(let why): "anchor_\(why)"
        }
        thawLastScreenOnceFitted(id, reason: reason)
    }

    /// What was typed while a session reconnected goes to the composer, which every session shares, only
    /// while that session is on screen, connected and drawn; otherwise it waits for the session to be shown.
    func offerHeldInputIfSelected(_ id: SavedWorkspace.ID) {
        guard state == .terminal(id),
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions),
              session.runtimeState == .connected,
              let carryover = reconnectCarryovers[id],
              !carryover.hasFrozenFrame,
              !carryover.heldInput.isEmpty else {
            return
        }
        composer.offerHeldInput(carryover.takeHeldInput())
    }

    /// Drops a session's last screen, noting why when there was one.
    func thawLastScreen(_ id: SavedWorkspace.ID, reason: String) {
        guard let carryover = reconnectCarryovers[id], carryover.hasFrozenFrame else { return }
        reconnectLog.record("thaw", [("session", VoiceMuxReconnectLog.sessionTag(id)), ("reason", reason)])
        carryover.thaw()
    }
}
