import Foundation

extension TmuxSessionController {
    /// Sends `key` to `paneID` by its name, so tmux encodes it for the pane. It goes on the writer queue straight
    /// from the caller, as `sendInput` does, so a key typed after it can't overtake it. The completion runs when
    /// tmux answers the send-keys (or the session can no longer send it); a key that fails is logged.
    func sendNamedKey(
        paneID: TmuxPaneID,
        _ key: TerminalNamedKey,
        completion: @escaping @Sendable (Bool) -> Void = { _ in }
    ) -> Bool {
        let command = "send-keys -t %\(paneID.rawValue) \(key.tmuxName)"
        // tmux refusing the send-keys (a %error, a pane gone) comes back only as false, so it is logged here.
        let logged: @Sendable (Bool) -> Void = { delivered in
            if !delivered { VoiceMuxLog.warning(.tmux, "input.namedKeyFailed", ["pane": paneID.rawValue]) }
            completion(delivered)
        }
        queue.async { [self] in
            admitTrackedInputOnWriter(completion: logged, timedFor: paneID) { client, token in
                let (result, assigned) = enqueueCommandTokenOnWriter(command, client: client)
                token.pointee = assigned
                return result
            }
        }
        return true
    }
}
