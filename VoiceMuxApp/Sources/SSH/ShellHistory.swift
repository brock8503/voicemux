import Foundation

/// A shell whose history file VoiceMux can read.
enum ShellHistoryShell: String, CaseIterable, Sendable {
    case bash
    case zsh
    case fish

    /// The shell a pane runs, from tmux's `#{pane_current_command}` ("zsh", "-bash" for a login shell,
    /// "/usr/local/bin/fish"); nil for anything else, such as a program running in it.
    init?(paneCurrentCommand command: String) {
        var name = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("-") { name.removeFirst() }
        name = String(name.split(separator: "/").last ?? "").lowercased()
        guard let shell = ShellHistoryShell(rawValue: name) else { return nil }
        self = shell
    }

    /// Where TPM puts the tmux plugin's command.
    static let pluginCommand = "~/.tmux/plugins/tmux-voicemux-plugin/bin/voicemux"

    /// The line for the shell's startup file that turns on instant history: the plugin's prompt hook, which bumps
    /// the pane's `@voicemux-hist` as each command ends.
    var hookLine: String {
        switch self {
        case .zsh, .bash: "eval \"$(\(Self.pluginCommand) shell-hook \(rawValue))\""
        case .fish: "\(Self.pluginCommand) shell-hook fish | source"
        }
    }

    /// The startup file `hookLine` goes in.
    var startupFile: String {
        switch self {
        case .zsh: "~/.zshrc"
        case .bash: "~/.bashrc"
        case .fish: "~/.config/fish/config.fish"
        }
    }

    /// Prints the end of the shell's history file, or nothing when there is none. Run by `sh`, since the login
    /// shell the server runs commands with may be fish. The variables are the ones the shells use when set in
    /// the environment; a HISTFILE set only in an interactive shell's startup file isn't seen here, so the usual
    /// default stands in.
    var remoteCommand: String {
        let path: String
        switch self {
        case .bash: path = "${HISTFILE:-$HOME/.bash_history}"
        case .zsh: path = "${HISTFILE:-${ZDOTDIR:-$HOME}/.zsh_history}"
        case .fish: path = "${XDG_DATA_HOME:-$HOME/.local/share}/fish/fish_history"
        }
        return "sh -c 'f=\"\(path)\"; [ -r \"$f\" ] && tail -c \(ShellHistory.readBytes) \"$f\"; exit 0'"
    }
}

/// The last commands of a pane's shell, newest first and each once, for the toolbar's history menu.
struct ShellHistory: Equatable, Sendable {
    /// How much of the end of a history file is read: enough for far more than the menu shows.
    static let readBytes = 262_144
    static let defaultLimit = 50

    let shell: ShellHistoryShell
    /// Newest first, without repeats.
    let entries: [String]

    /// The menu's header line: "bash · devbox · last 50".
    static func header(shell: ShellHistoryShell, serverName: String, limit: Int) -> String {
        "\(shell.rawValue) · \(serverName) · last \(limit)"
    }

    /// The newest `limit` commands of `chronological` (oldest first), each once at its newest place.
    static func recent(_ chronological: [String], limit: Int = defaultLimit) -> [String] {
        var seen: Set<String> = []
        var recent: [String] = []
        for command in chronological.reversed() where recent.count < limit {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            recent.append(trimmed)
        }
        return recent
    }

    /// The commands in a history file's bytes, oldest first. The read starts mid-file, so a first line that may be
    /// cut short is dropped when the file was longer than the read.
    static func commands(_ data: Data, shell: ShellHistoryShell, truncated: Bool = false) -> [String] {
        var bytes = [UInt8](data)
        if shell == .zsh { bytes = unmetafied(bytes) }
        var text = String(decoding: bytes, as: UTF8.self)
        if truncated, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        switch shell {
        case .bash: return bashCommands(text)
        case .zsh: return zshCommands(text)
        case .fish: return fishCommands(text)
        }
    }

    /// One command a line; with HISTTIMEFORMAT set, bash writes a `#<seconds>` line before each.
    private static func bashCommands(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            if line.hasPrefix("#"), line.dropFirst().allSatisfy(\.isNumber), line.count > 1 { return nil }
            return String(line)
        }
    }

    /// Plain lines, or extended ones (`: <start>:<elapsed>;<command>`). A line ending in a backslash goes on in
    /// the next, as zsh writes a command of several lines.
    private static func zshCommands(_ text: String) -> [String] {
        var commands: [String] = []
        var current: String?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            if current == nil {
                if line.isEmpty { continue }
                if line.hasPrefix(": "), let semicolon = line.firstIndex(of: ";"),
                   line[line.index(line.startIndex, offsetBy: 2)..<semicolon].allSatisfy({ $0.isNumber || $0 == ":" }) {
                    line = String(line[line.index(after: semicolon)...])
                }
            }
            if line.hasSuffix("\\") {
                current = (current.map { $0 + "\n" } ?? "") + line.dropLast()
                continue
            }
            commands.append((current.map { $0 + "\n" } ?? "") + line)
            current = nil
        }
        if let current { commands.append(current) }
        return commands
    }

    /// fish's `- cmd: <command>` records, whose `\n` and `\\` stand for a newline and a backslash.
    private static func fishCommands(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("- cmd: ") else { return nil }
            return unescapedFish(String(line.dropFirst("- cmd: ".count)))
        }
    }

    private static func unescapedFish(_ value: String) -> String {
        var result = ""
        var iterator = value.makeIterator()
        while let character = iterator.next() {
            guard character == "\\" else {
                result.append(character)
                continue
            }
            switch iterator.next() {
            case "n": result.append("\n")
            case "\\": result.append("\\")
            case let other?: result.append("\\"); result.append(other)
            case nil: result.append("\\")
            }
        }
        return result
    }

    /// zsh writes each byte from 0x83 up as 0x83 and the byte XOR 32 (its "metafied" form).
    private static func unmetafied(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x83, index + 1 < bytes.count {
                result.append(bytes[index + 1] ^ 32)
                index += 2
            } else {
                result.append(bytes[index])
                index += 1
            }
        }
        return result
    }

    /// Reads the history of the pane's `shell` over the session's SSH connection. Commands are never logged;
    /// only the shell, how many were found and a failure's error are.
    static func read(
        shell: ShellHistoryShell,
        limit: Int = defaultLimit,
        using claimedRoot: VoiceMuxSSHClaimedRoot,
        trace: VoiceMuxTransportStartupTrace
    ) async throws -> ShellHistory {
        let result: VoiceMuxSSHExecResult
        do {
            result = try await VoiceMuxSSHExecSession.run(
                using: claimedRoot, command: shell.remoteCommand, stdin: nil, trace: trace
            )
        } catch {
            VoiceMuxLog.warning(.ssh, "shellHistory.readFailed", ["shell": shell.rawValue], error: error)
            throw error
        }
        let history = ShellHistory(shell: shell, result: result, limit: limit)
        VoiceMuxLog.info(.ssh, "shellHistory.read", ["shell": shell.rawValue, "entries": history.entries.count])
        return history
    }

    init(shell: ShellHistoryShell, entries: [String]) {
        self.shell = shell
        self.entries = entries
    }

    /// The history in a read's result: none when the file was missing or couldn't be read.
    init(shell: ShellHistoryShell, result: VoiceMuxSSHExecResult, limit: Int = defaultLimit) {
        let truncated = result.stdout.count >= Self.readBytes
        self.init(
            shell: shell,
            entries: Self.recent(Self.commands(result.stdout, shell: shell, truncated: truncated), limit: limit)
        )
    }
}

/// Where a picked history entry goes: into the composer when it is open, else typed into the pane without
/// Enter. A command of several lines always goes to the composer, since its newlines would run its first line
/// in the shell.
enum ShellHistoryInsertion: Equatable {
    case composer(String)
    case pane(String)

    static func target(for command: String, isComposerOpen: Bool) -> ShellHistoryInsertion {
        if isComposerOpen || command.contains("\n") { return .composer(command) }
        return .pane(command)
    }
}
