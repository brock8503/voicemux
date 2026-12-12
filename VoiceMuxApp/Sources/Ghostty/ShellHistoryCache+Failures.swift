import Foundation

extension ShellHistoryCache {
    /// How a failed lookup of a pane's shell is logged: a pane that has gone (closed, or not yet known while the
    /// session attaches) is routine, so it's debug; anything else is an error.
    nonisolated static func shellLookupFailureLevel(_ error: any Error) -> VoiceMuxLogLevel {
        (error as? TmuxSessionController.PaneCurrentDirectoryError) == .paneUnavailable ? .debug : .error
    }

    /// Whether a failed lookup of a pane's shell means the session's connection to tmux is gone, not just the pane.
    nonisolated static func losesConnection(_ error: any Error) -> Bool {
        switch error as? TmuxSessionController.PaneCurrentDirectoryError {
        case .connectionLost?, .sessionUnavailable?: true
        default: false
        }
    }
}
