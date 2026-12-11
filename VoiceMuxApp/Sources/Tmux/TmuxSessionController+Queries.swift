import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    func paneCurrentDirectory(for paneID: TmuxPaneID) async throws -> String {
        try await paneQuery(.currentDirectory, for: paneID)
    }

    /// The program in the foreground of `paneID`, as tmux's `pane_current_command` names it: a shell
    /// while the pane is at its prompt.
    func paneCurrentCommand(for paneID: TmuxPaneID) async throws -> String {
        try await paneQuery(.currentCommand, for: paneID)
    }

    private func paneQuery(_ query: PaneQuery, for paneID: TmuxPaneID) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                submitPaneQueryOnWriter(
                    query,
                    paneID: paneID,
                    completion: { continuation.resume(with: $0) }
                )
            }
        }
    }

    /// Sends one tmux control-mode command and returns tmux's reply body,
    /// less one trailing newline. The command goes out byte for byte, so its
    /// quoting is the caller's. It must be one command: a line break or a `;`
    /// outside quotes would make tmux answer with more than one reply block,
    /// and the extra block would answer a later request. An empty or
    /// comment-only command parses to nothing and gets no reply block at all,
    /// so its request would take the next command's reply; it is rejected too.
    func run(_ command: String) async throws -> String {
        guard !command.contains(where: \.isNewline),
              !Self.isEmptyOrComment(command),
              !Self.containsCommandSeparator(command)
        else {
            throw TmuxCommandError.invalidCommand
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                submitCommandOnWriter(
                    command,
                    completion: { continuation.resume(with: $0) }
                )
            }
        }
    }

    /// The recent plain text of `paneID`, newest last, capped at 4096 bytes.
    /// A pane outside the current topology fails with `.paneUnavailable`
    /// before anything is written.
    func capturePane(_ paneID: TmuxPaneID, lines: Int) async throws -> TmuxPaneText {
        let command = TmuxPaneCapture.command(paneID: paneID, lines: lines)
        let body: String = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard topology?.panes.contains(where: { $0.id == paneID }) == true else {
                    continuation.resume(throwing: TmuxCommandError.paneUnavailable)
                    return
                }
                submitCommandOnWriter(command, completion: { continuation.resume(with: $0) })
            }
        }
        let (text, truncated) = TmuxPaneCapture.trimmed(body, lines: TmuxPaneCapture.clampedLines(lines))
        return TmuxPaneText(paneID: paneID, text: text, truncated: truncated)
    }

    /// Kills the session called exactly `name`. The target is `=name`, so tmux
    /// matches the name exactly rather than as a prefix or a glob (`dev` must
    /// not kill `dev-backend`). The name is single-quoted for tmux, a quote in it
    /// written `'\''`; an empty one or one holding a line break is rejected. A
    /// target isn't a format, so `#` stays as it is. Killing the
    /// session this client is attached to may throw `.sessionUnavailable` even
    /// though the kill succeeded: tmux sends `%exit` and closes before it replies.
    func killSession(named name: String) async throws {
        guard !name.isEmpty, !name.contains(where: \.isNewline) else {
            throw TmuxCommandError.invalidCommand
        }
        let quoted = name.replacingOccurrences(of: "'", with: #"'\''"#)
        _ = try await run("kill-session -t '=\(quoted)'")
    }

    /// Renames the session this client is attached to, and returns the name tmux gave it: tmux may
    /// change characters it can't keep (`.` and `:` become `_`). Throws `.invalidCommand`, with nothing
    /// sent, for a name that can't be one tmux word on one line.
    /// The session is renamed once `rename-session` succeeds: a read-back that fails then gives the name asked
    /// for as tmux keeps it. The topology takes the new name at once.
    func renameSession(to name: String) async throws -> String {
        guard Self.isValidWindowName(name) else { throw TmuxCommandError.invalidCommand }
        _ = try await run("rename-session -- \(Self.literalName(name))")
        var renamed = Self.sessionName(keeping: name)
        do {
            let readBack = try await run("display-message -p '#{session_name}'")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !readBack.isEmpty { renamed = readBack }
        } catch {
            let nsError = error as NSError
            VoiceMuxLog.warning(.tmux, "renameSession.readBackFailed", ["domain": nsError.domain, "code": nsError.code])
        }
        adoptSessionRename(to: renamed)
        return renamed
    }

    /// `name` as tmux keeps a session's name: a `.` or `:` in it becomes `_`.
    nonisolated static func sessionName(keeping name: String) -> String {
        String(name.map { $0 == "." || $0 == ":" ? "_" : $0 })
    }

    /// Republishes the topology under the session's new name, which GhosttyKit doesn't report.
    private func adoptSessionRename(to name: String) {
        queue.async { [self] in
            guard let current = topology, current.sessionName != name else { return }
            sessionRename = SessionRename(
                from: sessionRename?.from ?? current.sessionName, to: name, windowIDs: Set(current.windows.map(\.id))
            )
            let snapshot = TopologySnapshot(
                sessionName: name, windows: current.windows, panes: current.panes, activeWindowID: current.activeWindowID
            )
            topology = snapshot
            topologyRevision &+= 1
            DispatchQueue.main.async { self.callbacks.onTopology(snapshot) }
        }
    }

    /// Kills the session this client is attached to by its id (`$N`), which a rename leaves as it was. Like
    /// `killSession(named:)` it may throw `.sessionUnavailable` though the kill succeeded.
    func killCurrentSession() async throws {
        let id = try await currentSessionID()
        guard id.count > 1, id.first == "$", id.dropFirst().allSatisfy(\.isNumber) else {
            throw TmuxCommandError.invalidCommand
        }
        _ = try await run("kill-session -t '\(id)'")
    }

    /// The names of the other clients attached to this client's session.
    func otherClientNames() async throws -> [String] {
        let own = try await run("display-message -p '#{client_name}\t#{session_id}'")
        guard let (ownName, ownSession) = Self.clientAndSession(own.split(whereSeparator: \.isNewline).first) else {
            return []
        }
        let listing = try await run("list-clients -F '#{client_name}\t#{session_id}'")
        return listing.split(whereSeparator: \.isNewline).compactMap { line in
            guard let (name, session) = Self.clientAndSession(line),
                  session == ownSession, name != ownName
            else { return nil }
            return name
        }
    }

    private static func clientAndSession(_ line: Substring?) -> (String, String)? {
        guard let line else { return nil }
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count == 2, !fields[0].isEmpty, !fields[1].isEmpty else { return nil }
        return (String(fields[0]), String(fields[1]))
    }

    /// Detaches the client called exactly `name`. The name is a target, so it is single-quoted with a
    /// quote in it written `'\''` and `#` stays as it is; an empty one or one holding a line break is rejected.
    func detachClient(named name: String) async throws {
        guard !name.isEmpty, !name.contains(where: \.isNewline) else {
            throw TmuxCommandError.invalidCommand
        }
        let quoted = name.replacingOccurrences(of: "'", with: #"'\''"#)
        _ = try await run("detach-client -t '\(quoted)'")
    }

    /// The id (`$N`) of the session this client is attached to.
    func currentSessionID() async throws -> String {
        try await run("display-message -p '#{session_id}'").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// tmux's own window numbers, by window ID.
    func windowIndexes() async throws -> [TmuxWindowID: Int] {
        let body = try await run("list-windows -F '#{window_id} #{window_index}'")
        var indexes: [TmuxWindowID: Int] = [:]
        for line in body.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count == 2,
                  fields[0].hasPrefix("@"),
                  let id = UInt64(fields[0].dropFirst()),
                  let index = Int(fields[1])
            else { continue }
            indexes[TmuxWindowID(id)] = index
        }
        return indexes
    }

    /// Whether tmux would parse `command` to no command at all: it is blank,
    /// or its first word starts a comment.
    static func isEmptyOrComment(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("#")
    }

    /// Whether tmux's parser would split `command` at a `;`: one outside
    /// single and double quotes and not escaped with a backslash. Inside
    /// single quotes a backslash is literal; elsewhere it escapes the next
    /// character.
    static func containsCommandSeparator(_ command: String) -> Bool {
        var scan = CommandSeparatorScan()
        return command.contains { scan.separates(at: $0) }
    }
}

/// tmux's parser reading a command one character at a time, for where it would split it at a `;`.
private struct CommandSeparatorScan {
    private enum Quote { case none, single, double }

    private var quote = Quote.none
    private var escaped = false

    /// Whether `character`, next in the command, is a `;` tmux would split at.
    mutating func separates(at character: Character) -> Bool {
        if escaped {
            escaped = false
            return false
        }
        switch quote {
        case .single:
            // A backslash is literal inside single quotes.
            if character == "'" { quote = .none }
        case .double:
            if character == "\\" {
                escaped = true
            } else if character == "\"" {
                quote = .none
            }
        case .none:
            return separatesUnquoted(at: character)
        }
        return false
    }

    private mutating func separatesUnquoted(at character: Character) -> Bool {
        switch character {
        case "\\": escaped = true
        case "'": quote = .single
        case "\"": quote = .double
        case ";": return true
        default: break
        }
        return false
    }
}
