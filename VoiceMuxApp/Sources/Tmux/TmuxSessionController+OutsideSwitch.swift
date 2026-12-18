import Foundation
import GhosttyKit

/// tmux moves this client to another session in two cases. Under `detach-on-destroy off`, another client kills the
/// session and tmux moves this client rather than end it, then says the server's sessions changed (`%sessions-changed`,
/// tmux 3.8 checked). The session the app has open is gone: the controller ends it there, `.sessionEnded`, so the app
/// shows the ended card and its owner stops the link, which takes this client off the server. A `switch-client` aimed
/// at this client moves it with no sessions change; the session it left lives, so the move is followed as a rename.
///
/// The move holds the feed: GhosttyKit is given nothing of the other session until the move is known to be followed.
/// A sessions change earlier in the move's own chunk is read as the kill's.
extension TmuxSessionController {
    /// How long a move tmux made waits for tmux to say the server's sessions changed: tmux says it in the same pass as
    /// the move, so only the transport's chunking delays it.
    static let outsideSwitchWaitMilliseconds = 500

    enum OutsideSwitch {
        /// The move to `name`, and the chunks held since.
        case waiting(name: String, generation: Int, held: [Data])
        /// The session ended in a kill's move; nothing more is fed.
        case ended
    }

    /// tmux moved this client to `name`: the feed waits for a sessions change, or for the wait to pass.
    func beginOutsideSwitch(to name: String) {
        if case .ended = outsideSwitch { return }
        outsideSwitchGeneration += 1
        let generation = outsideSwitchGeneration
        outsideSwitch = .waiting(name: name, generation: generation, held: [])
        VoiceMuxLog.info(.tmux, "session.movedByTmux", [:])
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.outsideSwitchWaitMilliseconds)) { [weak self] in
            self?.followOutsideSwitch(generation: generation)
        }
    }

    /// Whether `data` stays out of GhosttyKit: the session ended in a kill's move, or a move is waiting.
    func holdsForOutsideSwitch(_ data: Data, sessionsChanged: Bool) -> Bool {
        switch outsideSwitch {
        case nil:
            return false
        case .ended:
            return true
        case .waiting(let name, let generation, var held):
            if sessionsChanged {
                outsideSwitch = .ended
                VoiceMuxLog.info(.tmux, "session.endedByMove", [:])
                publishState(.detached(.sessionEnded))
            } else {
                held.append(data)
                outsideSwitch = .waiting(name: name, generation: generation, held: held)
            }
            return true
        }
    }

    /// The session takes `name`, here and on main, as for a rename.
    func followSession(named name: String) {
        adoptSessionRename(to: name)
        DispatchQueue.main.async { self.callbacks.onSessionRenamed(name) }
    }

    /// No sessions change came: the session the client left lives, so the move is followed, and the held chunks fed.
    private func followOutsideSwitch(generation: Int) {
        guard case .waiting(let name, generation, let held) = outsideSwitch else { return }
        outsideSwitch = nil
        guard let client, !shuttingDown else { return }
        VoiceMuxLog.info(.tmux, "session.switchedByTmux", ["chunks": held.count])
        followSession(named: name)
        for chunk in held {
            var result = feedClient(client, chunk)
            if result == GHOSTTY_TMUX_RESULT_OK { result = feedPendingKittyRestores(to: client) }
            _ = drainOutbound()
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                handleClientFailure(result)
                return
            }
        }
    }
}
