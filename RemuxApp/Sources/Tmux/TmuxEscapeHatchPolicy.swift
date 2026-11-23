import Foundation

/// Whether a raw tmux command may go through the agent's escape hatch.
enum TmuxEscapeHatchDecision: Equatable, Sendable {
    case allowed
    /// `reason` is written for the model: it says what was refused and why.
    case denied(reason: String)
}

/// Screens a raw tmux command before the agent's `tmux` tool runs it with
/// `TmuxSessionController.run(_:)`. It refuses commands that would break
/// Remux's own control-mode client: resizing or refreshing it, detaching or
/// moving it, killing the server, blocking its command queue, rearranging the
/// layout it manages, or changing the options Remux relies on. It also refuses
/// commands that embed another command (if-shell, run-shell, bind-key, hooks,
/// prompts, menus, popups, choose modes), set an option whose value runs as
/// a command (hooks, command-alias, default-command, default-shell,
/// lock-command, copy-command, editor), or carry a `#()` format job, since
/// that command would run unchecked. Formats that expand their result a
/// second time (the `E` and `T` modifiers) and `set -F` are refused too: a
/// value tmux reads from elsewhere, such as a pane title, could carry a job.
/// So are commands that reach outside the session: server-access, and
/// save-buffer and load-buffer, which write and read files.
///
/// A job can also be built from parts the policy sees apart, so these are
/// refused too: a backslash escape tmux decodes into another character
/// (`\u0023`, `\043`, `\e`...), an environment variable tmux expands while
/// it reads the command (`$X`, `${X}`), an unquoted `;` or a line break that
/// starts another command, `set -a` on an option tmux expands as a format
/// (the status line, titles, `*-format` and `window-status-*` options, and
/// user `@` options), and any option value ending in `#`, which a later
/// value could complete into `#(`.
///
/// Commands that visibly run a shell command given in their own arguments,
/// such as `new-window '<cmd>'`, `pipe-pane '<cmd>'` and
/// `send-keys -X copy-pipe '<cmd>'`, stay allowed: the tmux tool always asks
/// the user first and shows the full command line. It does not run anything itself.
///
/// The command name is resolved as tmux resolves it: one of tmux's default
/// command aliases (`split-pane`, `info`, `choose-window`...), an exact name or
/// alias, else a unique prefix of a full name. Anything else is refused: an
/// ambiguous or unknown word, a `NAME=value` assignment, a `%hidden` or other
/// parser directive, so a newer tmux with more commands can't run one unseen.
enum TmuxEscapeHatchPolicy {
    static func check(_ command: String) -> TmuxEscapeHatchDecision {
        if command.unicodeScalars.contains(where: { $0 != "\t" && $0.properties.generalCategory == .control }) {
            return .denied(reason: "The tmux command contains a line break or control character, which could start another command.")
        }
        let parsed = Self.parse(command)
        if let problem = parsed.problem {
            return .denied(reason: problem)
        }
        let words = parsed.words
        guard let first = words.first else {
            return .denied(reason: "The tmux command is empty.")
        }
        if first.hasPrefix("#") {
            return .denied(reason: "The tmux command is only a comment.")
        }
        if let job = words.first(where: { $0.contains("#(") }) {
            return .denied(
                reason: "`\(job)` contains a #() format job, which runs a shell command the tmux tool can't check first."
            )
        }
        if let twice = words.first(where: Self.expandsFormatTwice) {
            return .denied(
                reason: "`\(twice)` uses the E or T format modifier, which expands text a second time and could run "
                    + "a #() job hidden in it. Use the format without that modifier."
            )
        }
        let arguments = Array(words.dropFirst())
        guard let name = Self.resolve(first) else {
            if let refused = Self.refusedNames.first(where: { $0.hasPrefix(first) }) {
                return .denied(
                    reason: "`\(first)` is not a unique tmux command and could mean `\(refused)`, "
                        + "which the tmux tool can't run. Spell the command out in full."
                )
            }
            return .denied(
                reason: "`\(first)` isn't a tmux command the tmux tool knows, so it can't run it. "
                    + "Start with a full tmux command name such as list-windows."
            )
        }
        return Self.decision(for: name, arguments: arguments)
    }

    /// Whether `word` holds a `#{...}` whose modifier list (the text before its
    /// `:`, with any `;`-separated modifiers and nested formats) contains `E` or
    /// `T`. Every `#{` is checked, so nested formats are checked on their own too.
    /// It errs toward refusing: modifier arguments containing E or T count.
    static func expandsFormatTwice(_ word: String) -> Bool {
        let characters = Array(word)
        var start = 0
        while start + 1 < characters.count {
            defer { start += 1 }
            guard characters[start] == "#", characters[start + 1] == "{" else { continue }
            var index = start + 2
            var depth = 0
            var modifiers = ""
            scan: while index < characters.count {
                let character = characters[index]
                if character == "#", index + 1 < characters.count {
                    let next = characters[index + 1]
                    if next == "{" { depth += 1 }
                    modifiers.append(character)
                    modifiers.append(next)
                    index += 2
                    continue
                }
                switch character {
                case "}":
                    if depth == 0 { break scan }
                    depth -= 1
                case ":" where depth == 0:
                    if modifiers.contains("E") || modifiers.contains("T") { return true }
                    break scan
                default:
                    break
                }
                modifiers.append(character)
                index += 1
            }
        }
        return false
    }

    // MARK: Rules

    private static let refusedNames = [
        "refresh-client", "resize-pane", "resize-window", "detach-client", "kill-server",
        "switch-client", "attach-session", "new-session", "wait-for", "source-file",
        "set-option", "set-window-option", "server-access", "save-buffer", "load-buffer",
    ] + commandEmbeddingNames + layoutNames

    /// Commands that take another tmux or shell command and run it later or
    /// on input, which would let a refused command through unchecked.
    private static let commandEmbeddingNames = [
        "if-shell", "run-shell", "bind-key", "set-hook", "command-prompt", "display-menu",
        "display-popup", "confirm-before", "choose-tree", "choose-client", "choose-buffer",
    ]

    /// Commands that rearrange or resize panes under Remux's own layout.
    private static let layoutNames = ["select-layout", "join-pane", "move-pane", "break-pane"]

    /// Options Remux's layout relies on; neither the full name nor any
    /// abbreviation of it can be set.
    private static let layoutOptions = ["window-size", "aggressive-resize"]

    /// Options whose value tmux runs as a command, so setting one would run
    /// a command the policy never sees: the shell, lock, copy, editor and alias options and
    /// every hook, as listed in tmux's options-table.c.
    private static let commandOptions = [
        "command-alias", "default-command", "default-shell", "lock-command", "copy-command", "editor",
        "after-bind-key", "after-capture-pane", "after-copy-mode", "after-display-message",
        "after-display-panes", "after-kill-pane", "after-list-buffers", "after-list-clients",
        "after-list-keys", "after-list-panes", "after-list-sessions", "after-list-windows",
        "after-load-buffer", "after-lock-server", "after-new-session", "after-new-window",
        "after-paste-buffer", "after-pipe-pane", "after-queue", "after-refresh-client",
        "after-rename-session", "after-rename-window", "after-resize-pane", "after-resize-window",
        "after-save-buffer", "after-select-layout", "after-select-pane", "after-select-window",
        "after-send-keys", "after-set-buffer", "after-set-environment", "after-set-hook",
        "after-set-option", "after-show-environment", "after-show-messages", "after-show-options",
        "after-split-window", "after-unbind-key",
        "alert-activity", "alert-bell", "alert-silence",
        "client-active", "client-attached", "client-detached", "client-focus-in", "client-focus-out",
        "client-resized", "client-session-changed", "client-light-theme", "client-dark-theme",
        "command-error",
        "pane-died", "pane-exited", "pane-focus-in", "pane-focus-out", "pane-mode-changed",
        "pane-set-clipboard", "pane-title-changed",
        "session-closed", "session-created", "session-renamed", "session-window-changed",
        "window-layout-changed", "window-linked", "window-pane-changed", "window-renamed",
        "window-resized", "window-unlinked",
    ]

    private static func decision(for name: String, arguments: [String]) -> TmuxEscapeHatchDecision {
        if commandEmbeddingNames.contains(name) {
            return .denied(reason: "\(name) runs another command that the tmux tool can't check first, so the tmux tool can't run it.")
        }
        if layoutNames.contains(name) {
            return .denied(reason: "\(name) would change the pane layout and sizes Remux manages, so the tmux tool can't run it.")
        }
        switch name {
        case "refresh-client":
            return .denied(reason: "refresh-client changes how Remux's own tmux client is sized and fed, so the tmux tool can't run it.")
        case "resize-pane", "resize-window":
            return .denied(reason: "\(name) would fight Remux, which sizes panes and windows to the phone's screen, so the tmux tool can't run it.")
        case "detach-client":
            return .denied(reason: "detach-client would disconnect Remux from tmux, so the tmux tool can't run it.")
        case "kill-server":
            return .denied(reason: "kill-server would end every tmux session and Remux's connection, so the tmux tool can't run it.")
        case "switch-client":
            return .denied(reason: "switch-client would move Remux's own client to another session, so the tmux tool can't run it.")
        case "attach-session":
            return .denied(reason: "attach-session would move Remux's own client to another session, so the tmux tool can't run it.")
        case "wait-for":
            return .denied(reason: "wait-for would block Remux's tmux command queue, so the tmux tool can't run it.")
        case "source-file":
            return .denied(reason: "source-file runs a file of arbitrary tmux commands, so the tmux tool can't run it.")
        case "server-access":
            return .denied(reason: "server-access changes which users can reach the tmux server, so the tmux tool can't run it.")
        case "save-buffer", "load-buffer":
            return .denied(reason: "\(name) writes or reads files on the server, so the tmux tool can't run it.")
        case "new-session":
            guard Self.flags(arguments, valued: "cefFnstxy").contains("d") else {
                return .denied(reason: "new-session would attach Remux's own client to the new session. Add -d to create it detached.")
            }
            return .allowed
        case "set-option", "set-window-option":
            if Self.flagWords(arguments, valued: "t").contains(where: { $0.contains("F") }) {
                return .denied(reason: "\(name) -F expands formats in the value, which could run a hidden #() job, so the tmux tool can't run it.")
            }
            guard let option = Self.positionals(arguments, valued: "t").first else { return .allowed }
            if option.hasPrefix("@remux") || Self.abbreviates(option, anyOf: layoutOptions) {
                return .denied(reason: "\(name) can't change `\(option)`: Remux relies on window-size, aggressive-resize and its own @remux options.")
            }
            if Self.abbreviates(option, anyOf: commandOptions) {
                return .denied(reason: "\(name) can't change `\(option)`: its value runs as a command (a hook, alias or shell) that the tmux tool can't check first.")
            }
            if Self.flags(arguments, valued: "t").contains("a"), Self.expandsAsFormat(option) {
                return .denied(
                    reason: "\(name) -a can't append to `\(option)`: tmux expands it as a format, and appended text could "
                        + "complete a #() job. Set the whole value at once."
                )
            }
            if let value = Self.positionals(arguments, valued: "t").dropFirst().first, value.hasSuffix("#") {
                return .denied(
                    reason: "\(name) can't set a value ending in `#`: text added after it could make a #() job. "
                        + "End the value with another character."
                )
            }
            return .allowed
        default:
            return .allowed
        }
    }

    /// Options tmux expands as formats, by full name; any abbreviation counts.
    private static let formatOptions = [
        "status-left", "status-right", "status-format", "set-titles-string", "pane-border-format",
        "window-status-format", "window-status-current-format", "window-status-separator",
        "automatic-rename-format", "copy-mode-position-format",
    ]

    /// Whether the option `word` names (an `[index]` suffix ignored) may be expanded as a format: a user
    /// `@` option, any `*-format` or `window-status-*` option, or an abbreviation of a `formatOptions` name.
    private static func expandsAsFormat(_ word: String) -> Bool {
        let name = String(word.prefix { $0 != "[" })
        return name.hasPrefix("@") || name.hasSuffix("-format") || name.hasPrefix("window-status-")
            || abbreviates(name, anyOf: formatOptions)
    }

    /// Whether the option name `word` (an `[index]` suffix ignored) is one of
    /// `names` or a prefix of one, since tmux accepts a unique prefix as the name.
    private static func abbreviates(_ word: String, anyOf names: [String]) -> Bool {
        let name = String(word.prefix { $0 != "[" })
        guard !name.isEmpty else { return false }
        return names.contains { $0.hasPrefix(name) }
    }

    /// The words after the flags that `flags(_:valued:)` reads.
    private static func positionals(_ arguments: [String], valued: String) -> [String] {
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            if word == "--" { return Array(arguments.dropFirst(index + 1)) }
            guard word.hasPrefix("-"), word.count > 1 else { break }
            for (offset, letter) in word.dropFirst().enumerated() where valued.contains(letter) {
                if offset == word.count - 2 { index += 1 }
                break
            }
            index += 1
        }
        return Array(arguments.dropFirst(index))
    }

    /// The flag clusters at the start of `arguments` (such as `-gF`), read as
    /// `flags(_:valued:)` reads them, each whole.
    private static func flagWords(_ arguments: [String], valued: String) -> [String] {
        var found: [String] = []
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            guard word.hasPrefix("-"), word.count > 1, word != "--" else { break }
            found.append(word)
            for (offset, letter) in word.dropFirst().enumerated() where valued.contains(letter) {
                if offset == word.count - 2 { index += 1 }
                break
            }
            index += 1
        }
        return found
    }

    /// The single-letter flags in `arguments`, read as tmux's getopt reads
    /// them: clusters such as `-dP`, stopping at `--` or the first word that
    /// is not a flag. A letter in `valued` takes a value, the rest of its
    /// cluster or the next word.
    private static func flags(_ arguments: [String], valued: String) -> Set<Character> {
        var found = Set<Character>()
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            guard word.hasPrefix("-"), word.count > 1, word != "--" else { break }
            for (offset, letter) in word.dropFirst().enumerated() {
                found.insert(letter)
                if valued.contains(letter) {
                    if offset == word.count - 2 { index += 1 }
                    break
                }
            }
            index += 1
        }
        return found
    }

    // MARK: Command names

    /// tmux's commands and their aliases.
    private static let commands: [(name: String, alias: String?)] = [
        ("attach-session", "attach"), ("bind-key", "bind"), ("break-pane", "breakp"),
        ("capture-pane", "capturep"), ("choose-buffer", nil), ("choose-client", nil),
        ("choose-tree", nil), ("clear-history", "clearhist"), ("clear-prompt-history", "clearphist"),
        ("clock-mode", nil), ("command-prompt", nil), ("confirm-before", "confirm"),
        ("copy-mode", nil), ("customize-mode", nil), ("delete-buffer", "deleteb"),
        ("detach-client", "detach"), ("display-menu", "menu"), ("display-message", "display"),
        ("display-popup", "popup"), ("display-panes", "displayp"), ("find-window", "findw"),
        ("has-session", "has"), ("if-shell", "if"), ("join-pane", "joinp"),
        ("kill-pane", "killp"), ("kill-server", nil), ("kill-session", nil),
        ("kill-window", "killw"), ("last-pane", "lastp"), ("last-window", "last"),
        ("link-window", "linkw"), ("list-buffers", "lsb"), ("list-clients", "lsc"),
        ("list-commands", "lscm"), ("list-keys", "lsk"), ("list-panes", "lsp"),
        ("list-sessions", "ls"), ("list-windows", "lsw"), ("load-buffer", "loadb"),
        ("lock-client", "lockc"), ("lock-server", "lock"), ("lock-session", "locks"),
        ("move-pane", "movep"), ("move-window", "movew"), ("new-session", "new"),
        ("new-window", "neww"), ("next-layout", "nextl"), ("next-window", "next"),
        ("paste-buffer", "pasteb"), ("pipe-pane", "pipep"), ("previous-layout", "prevl"),
        ("previous-window", "prev"), ("refresh-client", "refresh"), ("rename-session", "rename"),
        ("rename-window", "renamew"), ("resize-pane", "resizep"), ("resize-window", "resizew"),
        ("respawn-pane", "respawnp"), ("respawn-window", "respawnw"), ("rotate-window", "rotatew"),
        ("run-shell", "run"), ("save-buffer", "saveb"), ("select-layout", "selectl"),
        ("select-pane", "selectp"), ("select-window", "selectw"), ("send-keys", "send"),
        ("send-prefix", nil), ("server-access", nil), ("set-buffer", "setb"),
        ("set-environment", "setenv"), ("set-hook", nil), ("set-option", "set"),
        ("set-window-option", "setw"), ("show-buffer", "showb"), ("show-environment", "showenv"),
        ("show-hooks", nil), ("show-messages", "showmsgs"), ("show-options", "show"),
        ("show-prompt-history", "showphist"), ("show-window-options", "showw"),
        ("source-file", "source"), ("split-window", "splitw"), ("start-server", "start"),
        ("suspend-client", "suspendc"), ("swap-pane", "swapp"), ("swap-window", "swapw"),
        ("switch-client", "switchc"), ("unbind-key", "unbind"), ("unlink-window", "unlinkw"),
        ("wait-for", "wait"),
    ]

    /// tmux's default `command-alias` entries (options-table.c), which tmux
    /// expands before it looks the command up. Setting command-alias is refused,
    /// so these are the only ones.
    private static let defaultAliases: [String: String] = [
        "split-pane": "split-window", "splitp": "split-window",
        "server-info": "show-messages", "info": "show-messages",
        "choose-window": "choose-tree", "choose-session": "choose-tree",
    ]

    /// The full command `word` names, as tmux resolves it: a default command
    /// alias, else an alias or full name exactly, else the one full name it
    /// prefixes.
    static func resolve(_ word: String) -> String? {
        if let aliased = defaultAliases[word] { return aliased }
        if let exact = commands.first(where: { $0.name == word || $0.alias == word }) {
            return exact.name
        }
        let prefixed = commands.filter { $0.name.hasPrefix(word) }
        return prefixed.count == 1 ? prefixed[0].name : nil
    }

    // MARK: Words

    private struct Parsed {
        var words: [String]
        /// Why the command can't be checked, for the model; nil when it can.
        var problem: String?
    }

    /// `command` split into words as tmux's parser splits them, with quotes
    /// removed: single quotes are literal, double quotes and bare words take
    /// backslash escapes. An escaped punctuation mark or space stands for
    /// itself, as in tmux.
    static func words(_ command: String) -> [String] {
        parse(command).words
    }

    /// Splits `command` as `words(_:)` does and notes the first thing tmux would read differently from
    /// those words: outside single quotes, a backslash before a letter, digit or nothing (tmux decodes
    /// `\e`, `\n`, `\u0023`, `\043` and more into other characters), a `$` that starts an environment
    /// variable, and an unquoted `;`, which ends the command.
    private static func parse(_ command: String) -> Parsed {
        enum Quote { case none, single, double }
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote = Quote.none
        var problem: String?
        let characters = Array(command)
        var index = 0
        func note(_ text: String) { if problem == nil { problem = text } }
        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            index += 1
            switch (quote, character) {
            case (.single, "'"):
                quote = .none
            case (.single, _):
                current.append(character)
            case (_, "\\"):
                inWord = true
                guard let next else {
                    note("The tmux command ends in a backslash, which tmux reads as joining the next line. Remove it.")
                    continue
                }
                if next.isLetter || next.isNumber {
                    note("`\\\(next)` is a tmux escape the tmux tool can't check, so it can't run the command. Write the character itself.")
                }
                current.append(next)
                index += 1
            case (_, "$") where next.map { $0 == "{" || $0 == "_" || $0.isLetter || $0.isNumber } ?? false:
                note(
                    "`$` before a name expands an environment variable when tmux reads the command, which the tmux "
                        + "tool can't check. Put the text in single quotes to keep it literal."
                )
                current.append(character)
                inWord = true
            case (.double, "\""):
                quote = .none
            case (.double, _):
                current.append(character)
            case (.none, "'"):
                quote = .single
                inWord = true
            case (.none, "\""):
                quote = .double
                inWord = true
            case (.none, ";"):
                note("An unquoted `;` starts another tmux command, and the tmux tool runs one command at a time. Send each on its own.")
                current.append(character)
                inWord = true
            case (.none, _) where character.isWhitespace:
                if inWord {
                    words.append(current)
                    current = ""
                    inWord = false
                }
            case (.none, _):
                current.append(character)
                inWord = true
            }
        }
        if inWord { words.append(current) }
        return Parsed(words: words, problem: problem)
    }
}
