import Foundation

extension TmuxEscapeHatchPolicy {
    /// Commands refused whatever their arguments, and why; each reason goes on ", so the tmux tool can't run it."
    static let refusedByName: [String: String] = [
        "refresh-client": "refresh-client changes how VoiceMux's own tmux client is sized and fed",
        "detach-client": "detach-client would disconnect VoiceMux from tmux",
        "kill-server": "kill-server would end every tmux session and VoiceMux's connection",
        "switch-client": "switch-client would move VoiceMux's own client to another session",
        "attach-session": "attach-session would move VoiceMux's own client to another session",
        "wait-for": "wait-for would block VoiceMux's tmux command queue",
        "source-file": "source-file runs a file of arbitrary tmux commands",
        "server-access": "server-access changes which users can reach the tmux server",
        "save-buffer": "save-buffer writes or reads files on the server",
        "load-buffer": "load-buffer writes or reads files on the server"
    ]
}
