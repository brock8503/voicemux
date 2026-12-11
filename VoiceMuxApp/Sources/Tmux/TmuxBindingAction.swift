import Foundation

/// What a prefix-table binding does in the app. Commands tmux can run for VoiceMux's control client go over the
/// control channel, each first checked by `TmuxEscapeHatchPolicy`. A command that needs a client of its own (a
/// prompt, a menu, a chooser, a confirmation, copy mode) opens the app's own UI for it when the app has one, and a
/// refused command, an interactive one the app can't show, or one that runs a shell command, is refused whole:
/// no part of a binding's command list runs then. A shell command is never run from a key, since only the agent's
/// tmux tool asks the user first.
enum TmuxBindingAction: Equatable {
    /// `send-prefix`, `-2` for the second prefix.
    case sendPrefix(secondary: Bool)
    case copyMode
    /// `resize-pane -Z`.
    case toggleZoom
    /// `choose-tree` and `choose-session`: the session switcher.
    case showSessions
    /// `choose-tree -w` and `choose-window`: the window list.
    case showWindows
    /// `confirm-before kill-pane`: the app's close confirmation.
    case confirmClosePane
    case confirmCloseWindow
    /// `detach-client`: back to the app's Home, as its Home button does. The session stays on the server, and
    /// detach-client is never sent: VoiceMux's control client stays attached until the app leaves the session.
    case goHome
    /// The commands to send in order; `targeted(_:at:)` aims the first at the focused pane.
    case run([String])
    /// A short message for the user.
    case refuse(String)

    static let promptRefusal = "tmux: that key opens a prompt or menu VoiceMux can't show"
    static let shellRefusal = "tmux: that key runs a shell command, which VoiceMux won't run from a key"
    static let policyRefusal = "tmux: VoiceMux can't run that key's command"

    /// Commands that need a client of their own, which VoiceMux's control client isn't.
    private static let interactiveNames: Set<String> = [
        "command-prompt", "display-menu", "display-popup", "confirm-before", "choose-tree", "choose-client",
        "choose-buffer", "customize-mode", "display-panes", "find-window", "suspend-client", "lock-client",
        "lock-session", "lock-server",
    ]

    /// Each command's flags that take a value, as tmux's command table lists them, for the commands whose words
    /// after the flags are a shell command.
    private static let shellCommandFlags: [String: String] = [
        "split-window": "clptFe", "new-window": "cenFt", "respawn-pane": "cet", "respawn-window": "cet",
        "new-session": "cefFnstxy",
    ]

    /// Commands whose `-t` names a pane, with their flags that take a value.
    private static let paneTargetFlags: [String: String] = [
        "split-window": "clptFe", "select-pane": "tT", "kill-pane": "t", "send-keys": "Nt", "swap-pane": "st",
        "respawn-pane": "cet", "clear-history": "t", "clock-mode": "t", "paste-buffer": "bst",
        "display-message": "cFt", "copy-mode": "st", "resize-pane": "txy"
    ]

    /// What the trace names the action by: never the binding's key or commands.
    var traceLabel: String {
        switch self {
        case .sendPrefix: "sendPrefix"
        case .copyMode: "copyMode"
        case .toggleZoom: "toggleZoom"
        case .showSessions: "showSessions"
        case .showWindows: "showWindows"
        case .confirmClosePane: "confirmClosePane"
        case .confirmCloseWindow: "confirmCloseWindow"
        case .goHome: "goHome"
        case .run: "run"
        case .refuse: "refuse"
        }
    }

    static func plan(_ binding: TmuxKeyBinding) -> TmuxBindingAction {
        let commands = binding.commands.map { (text: $0, words: TmuxEscapeHatchPolicy.words($0)) }
        if commands.count == 1, let single = commands.first,
           let mapped = appAction(single.words) ?? homeAction(single.words) {
            return mapped
        }
        for command in commands {
            guard let first = command.words.first, let name = TmuxEscapeHatchPolicy.resolve(first) else {
                return .refuse(policyRefusal)
            }
            if name == "run-shell" || name == "if-shell" || name == "pipe-pane" || runsShellCommand(name, command.words) {
                return .refuse(shellRefusal)
            }
            if interactiveNames.contains(name) { return .refuse(promptRefusal) }
            // send-prefix is the app's to send, and only alone.
            if name == "send-prefix" { return .refuse(policyRefusal) }
            guard case .allowed = TmuxEscapeHatchPolicy.check(command.text) else { return .refuse(policyRefusal) }
        }
        return .run(binding.commands)
    }

    /// The app's own action for a lone command that has one.
    private static func appAction(_ words: [String]) -> TmuxBindingAction? {
        guard let first = words.first, let name = TmuxEscapeHatchPolicy.resolve(first) else { return nil }
        let arguments = Array(words.dropFirst())
        let flags = Set(flagLetters(arguments, valued: "").map(String.init))
        switch (first, name) {
        case ("choose-window", _): return .showWindows
        case ("choose-session", _): return .showSessions
        case (_, "send-prefix"): return .sendPrefix(secondary: flags.contains("2"))
        case (_, "copy-mode"): return .copyMode
        case (_, "resize-pane") where flags.contains("Z"): return .toggleZoom
        case (_, "choose-tree"): return flags.contains("w") ? .showWindows : .showSessions
        case (_, "confirm-before"):
            let confirmed = positionals(arguments, valued: "cpt").first.map(TmuxEscapeHatchPolicy.words) ?? []
            switch confirmed.first.flatMap(TmuxEscapeHatchPolicy.resolve) {
            case "kill-pane" where confirmed.count == 1: return .confirmClosePane
            case "kill-window" where confirmed.count == 1: return .confirmCloseWindow
            default: return nil
            }
        default:
            return nil
        }
    }

    /// `detach-client`, with any flags: none of them leaves the session another way VoiceMux could follow.
    private static func homeAction(_ words: [String]) -> TmuxBindingAction? {
        words.first.flatMap(TmuxEscapeHatchPolicy.resolve) == "detach-client" ? .goHome : nil
    }

    private static func runsShellCommand(_ name: String, _ words: [String]) -> Bool {
        if name == "send-keys" { return words.dropFirst().contains { $0.contains("pipe") } }
        guard let valued = shellCommandFlags[name] else { return false }
        return !positionals(Array(words.dropFirst()), valued: valued).isEmpty
    }

    /// `commands` with the first one aimed at `pane` when its `-t` names a pane and it has none, so the key acts
    /// on the pane on screen; the rest follow tmux's own idea of the current pane, as they would in tmux.
    static func targeted(_ commands: [String], at pane: TmuxPaneID?) -> [String] {
        guard let pane, let first = commands.first else { return commands }
        let words = TmuxEscapeHatchPolicy.words(first)
        guard let word = words.first, let name = TmuxEscapeHatchPolicy.resolve(word),
              let valued = paneTargetFlags[name],
              !flagLetters(Array(words.dropFirst()), valued: valued).contains("t"),
              let range = first.range(of: word)
        else { return commands }
        var aimed = first
        aimed.insert(contentsOf: " -t %\(pane.rawValue)", at: range.upperBound)
        return [aimed] + commands.dropFirst()
    }

    /// The single-letter flags at the start of `arguments`, as tmux's getopt reads them: a letter in `valued`
    /// takes the rest of its cluster or the next word.
    private static func flagLetters(_ arguments: [String], valued: String) -> [Character] {
        var letters: [Character] = []
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            guard word.hasPrefix("-"), word.count > 1, word != "--" else { break }
            for (offset, letter) in word.dropFirst().enumerated() {
                letters.append(letter)
                if valued.contains(letter) {
                    if offset == word.count - 2 { index += 1 }
                    break
                }
            }
            index += 1
        }
        return letters
    }

    /// The words after the flags `flagLetters` reads.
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
}
