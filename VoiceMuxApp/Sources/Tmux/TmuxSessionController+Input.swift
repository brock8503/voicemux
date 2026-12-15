import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    func sendInput(paneID: TmuxPaneID, _ bytes: Data) -> Bool {
        guard !bytes.isEmpty else { return true }
        noteEnter(in: bytes, paneID: paneID)
        queue.async { [self, bytes] in
            guard let client, outboundSink != nil, !shuttingDown else {
                DispatchQueue.main.async { self.callbacks.onRequestFailed(.sendInput) }
                return
            }
            // One send-keys at a time is timed for the round trip; tmux answering it reports a failure as an
            // untracked send's error would.
            if roundTripStarts.isEmpty {
                admitTrackedInputOnWriter(completion: { _ in }, timedFor: paneID) { client, token in
                    bytes.withUnsafeBytes { buffer in
                        ghostty_tmux_client_send_pane_input_tracked(
                            client,
                            paneID.rawValue,
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            buffer.count,
                            token
                        )
                    }
                }
                return
            }
            _ = admitActiveViewportClaimIfNeeded()
            let result = bytes.withUnsafeBytes { buffer in
                ghostty_tmux_client_send_pane_input(
                    client,
                    paneID.rawValue,
                    buffer.bindMemory(to: UInt8.self).baseAddress,
                    buffer.count
                )
            }
            if result == GHOSTTY_TMUX_RESULT_OK {
                keySent(to: paneID)
                _ = drainOutbound()
            } else {
                reportImmediateFailure(result, request: .sendInput)
            }
        }
        return true
    }

    /// Tells the session that Enter went to `paneID`, so its shell history is read again. Never the bytes.
    private func noteEnter(in bytes: Data, paneID: TmuxPaneID) {
        guard bytes.contains(0x0D) else { return }
        let callbacks = callbacks
        DispatchQueue.main.async { callbacks.onEnterSent(paneID) }
    }

    /// Sends one terminal payload and completes only when tmux answers for
    /// that exact send-keys command (or the session can no longer do so).
    func sendTrackedInput(
        paneID: TmuxPaneID,
        _ bytes: Data,
        completion: @escaping @Sendable (Bool) -> Void
    ) -> Bool {
        guard !bytes.isEmpty else { return false }
        noteEnter(in: bytes, paneID: paneID)
        queue.async { [self, bytes] in
            admitTrackedInputOnWriter(completion: completion, timedFor: paneID) { client, token in
                bytes.withUnsafeBytes { buffer in
                    ghostty_tmux_client_send_pane_input_tracked(
                        client,
                        paneID.rawValue,
                        buffer.bindMemory(to: UInt8.self).baseAddress,
                        buffer.count,
                        token
                    )
                }
            }
        }
        return true
    }

    /// Pastes text into a pane the way tmux pastes a buffer: tmux, which
    /// knows the pane's modes, wraps it in a bracketed paste when the pane's
    /// program asked for one. Completes once tmux has written the text to
    /// the pane (or the session can no longer do so).
    func sendPaste(
        paneID: TmuxPaneID,
        _ text: String,
        completion: @escaping @Sendable (Bool) -> Void
    ) -> Bool {
        guard !text.isEmpty else { return false }
        queue.async { [self] in
            admitTrackedInputOnWriter(completion: completion) { client, token in
                var text = text
                return text.withUTF8 { buffer in
                    ghostty_tmux_client_paste_pane(
                        client,
                        paneID.rawValue,
                        buffer.baseAddress,
                        buffer.count,
                        token
                    )
                }
            }
        }
        return true
    }

    /// `timedFor` is the pane a send-keys goes to: its answer times the round trip, and its key may be predicted.
    private func admitTrackedInputOnWriter(
        completion: @escaping @Sendable (Bool) -> Void,
        timedFor paneID: TmuxPaneID? = nil,
        _ admit: (ghostty_tmux_client_t, UnsafeMutablePointer<UInt64>) -> ghostty_tmux_result_e
    ) {
        preconditionOnWriterQueue()
        guard let client, outboundSink != nil, !shuttingDown else {
            reportRequestFailure(.sendInput)
            completion(false)
            return
        }
        _ = admitActiveViewportClaimIfNeeded()
        var token: UInt64 = 0
        let result = admit(client, &token)
        guard result == GHOSTTY_TMUX_RESULT_OK else {
            reportImmediateFailure(result, request: .sendInput)
            completion(false)
            return
        }
        requestsByToken[token] = .trackedInput(completion)
        if let paneID {
            roundTripStarts[token] = roundTripClock.now
            keySent(to: paneID)
        }
        _ = drainOutbound()
    }

    func setClientSize(
        cols: UInt32,
        rows: UInt32,
        claimActiveViewport: Bool = false
    ) {
        guard cols > 0, rows > 0, cols <= UInt16.max, rows <= UInt16.max else {
            VoiceMuxLog.error(.tmux, "clientSize.rejected", ["cols": cols, "rows": rows])
            DispatchQueue.main.async { self.callbacks.onRequestFailed(.setClientSize) }
            return
        }
        let nextSize = ClientSize(cols: cols, rows: rows)
        queue.async { [self] in
            guard !shuttingDown else { return }
            guard client != nil else {
                clientSize = nextSize
                return
            }
            // A client that has ended (tmux's %exit, a closed channel) can't
            // take a size; keep it for the next attach instead of failing a
            // resize the user never asked for.
            if clientHasEnded {
                if clientSize != nextSize {
                    VoiceMuxLog.info(.tmux, "clientSize.kept", ["state": clientEndKind])
                }
                clientSize = nextSize
                return
            }
            var admittedWork = false
            if clientSize != nextSize {
                guard admitClientSizeOnWriter(nextSize) else { return }
                clientSize = nextSize
                admittedWork = true
            }
            if claimActiveViewport, admitActiveViewportClaimIfNeeded() {
                admittedWork = true
            }
            if admittedWork { _ = drainOutbound() }
        }
    }

    /// Whether this attach is over: the client ended or the link closed.
    /// Writer queue only.
    var clientHasEnded: Bool {
        switch state {
        case .closed, .detached(.some): true
        default: false
        }
    }

    private var clientEndKind: String {
        if case .closed = state { return "closed" }
        return "detached"
    }
}
