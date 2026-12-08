import Foundation

/// Which tmux server, and which of its sessions, a control client attached to: the server's process id, the
/// session's id and when the session was made. A restarted server numbers its panes (and sessions) from the start
/// again, so a reconnect gives a pane the kitty uploads an earlier client kept only when this matches, never to
/// another server's pane of the same id, whose placeholders could name a different picture by the same number.
struct TmuxServerIdentity: Equatable, Sendable {
    let serverPID: UInt64
    let sessionID: UInt64
    let sessionCreated: UInt64

    /// What starts the line the launch script prints before tmux starts (`SSHTmuxControlCommandBuilder`).
    static let linePrefix = "voicemux-tmux-server"
    /// The tmux format that prints the line's fields.
    static let format = "\(linePrefix) #{pid} #{session_id} #{session_created}"
    /// Asks tmux over the control channel for the line, for a session the launch script created: it printed none,
    /// as the session didn't exist yet.
    static let queryCommand = "display-message -p '\(format)'"

    /// The last identity line in `startupOutput`, what the server printed before tmux's control protocol began;
    /// nil when there is none (no tmux server or session yet, or a server older than the formats).
    static func parse(startupOutput: Data) -> TmuxServerIdentity? {
        let text = String(decoding: startupOutput, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            if let identity = TmuxServerIdentity(line: line.trimmingCharacters(in: .whitespaces)) {
                return identity
            }
        }
        return nil
    }

    init(serverPID: UInt64, sessionID: UInt64, sessionCreated: UInt64) {
        self.serverPID = serverPID
        self.sessionID = sessionID
        self.sessionCreated = sessionCreated
    }

    /// `voicemux-tmux-server <pid> $<session> <created>`.
    init?(line: String) {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count == 4, fields[0] == Self.linePrefix, fields[2].first == "$",
              let pid = UInt64(fields[1]), let session = UInt64(fields[2].dropFirst()),
              let created = UInt64(fields[3])
        else { return nil }
        self.init(serverPID: pid, sessionID: session, sessionCreated: created)
    }
}
