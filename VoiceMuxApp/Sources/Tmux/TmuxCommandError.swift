import Foundation

/// Why a tmux command sent through `TmuxSessionController.run(_:)` failed.
enum TmuxCommandError: LocalizedError, Equatable, Sendable {
    case sessionUnavailable
    /// The connection to tmux was lost; the session goes on in tmux, and a reconnect attaches to it again.
    case connectionLost
    case paneUnavailable
    /// The command can't go out as exactly one command with one reply: it was
    /// empty or only a comment, or held a line break or a `;` that would start
    /// a second command.
    case invalidCommand
    /// tmux answered with an error (a `%error` reply); the associated text is tmux's message.
    case commandFailed(String)
    /// tmux didn't take the command, skipped it, or sent a reply that isn't one. Not tmux refusing the
    /// command, so a caller can tell an old tmux's `%error` from a client that failed.
    case commandUnanswered(String)

    var errorDescription: String? {
        switch self {
        case .sessionUnavailable:
            return "The tmux session is no longer available."
        case .connectionLost:
            return "The connection to the tmux server was lost."
        case .paneUnavailable:
            return "That pane is not in the current tmux session."
        case .invalidCommand:
            return "A tmux command must be one non-empty command on a single line."
        case .commandFailed(let detail):
            return detail.isEmpty ? "tmux reported an error." : detail
        case .commandUnanswered(let detail):
            return detail
        }
    }
}
