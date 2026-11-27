import Foundation

/// Decides which tool calls wait for the user. Read and navigate tools never
/// do; destructive tools always do; act tools do unless the user lets the
/// agent type freely, or the call is `run_command` with an allowlisted command
/// sent to a pane whose foreground program is a shell.
struct AgentApprovalPolicy: Equatable, Sendable {
    var typeFreely: Bool = false
    var fullControlEnabled: Bool = false
    /// Commands that may run without approval, matched word by word. Only
    /// commands that read nothing sensitive and run nothing else belong here:
    /// build tools run project scripts, git runs programs named in repo
    /// config (fsmonitor, pager, diff drivers, filters), and cat prints
    /// secrets and raw terminal escapes, so `git` and `cat` are never allowed.
    var allowlistedCommandPrefixes: [String] = ["ls", "pwd"]

    /// Foreground programs that read a typed line as a shell command.
    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "nu", "pwsh"]

    /// Programs refused even when the user lists them.
    private static let neverAllowlisted: Set<String> = ["git", "cat"]

    /// Whether `command` (a pane's foreground program, possibly a path or a
    /// login shell's `-zsh`) is a known shell.
    static func isShell(_ command: String?) -> Bool {
        guard let command else { return false }
        let unprefixed = command.hasPrefix("-") ? command.dropFirst() : Substring(command)
        let name = unprefixed.split(separator: "/", omittingEmptySubsequences: false).last ?? unprefixed
        return shells.contains(String(name))
    }

    /// `paneCommand` is the foreground program of the pane the call targets,
    /// nil when unknown; allowlisted commands still need approval unless it
    /// is a shell, since another program would read the line differently.
    func requiresApproval(tool: VoiceMuxToolDefinition, arguments: AgentToolArguments, paneCommand: String? = nil) -> Bool {
        switch tool.tier {
        case .read, .navigate:
            return false
        case .destructive:
            return true
        case .act:
            if typeFreely { return false }
            if tool.name == "run_command", let command = try? arguments.string("command") {
                return !(Self.isShell(paneCommand) && isAllowlisted(command))
            }
            return true
        }
    }

    // MARK: Allowlist

    /// Characters that let a shell line do more than run one plain command:
    /// chaining, substitution, redirection, expansion, globbing (including
    /// zsh glob qualifiers), history expansion, quoting and escaping (which
    /// could hide a refused word), and comments.
    private static let shellSyntax = Set(#";&|`<>$()!\{}*?[]~#'"^"#)

    /// Whether `command` is allowlisted: every character printable ASCII with
    /// no shell syntax, its words starting with an allowlisted prefix, and
    /// its program (by basename) not `git` or `cat`.
    func isAllowlisted(_ command: String) -> Bool {
        let printable = command.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
        guard printable, !command.contains(where: Self.shellSyntax.contains) else { return false }
        let words = command.split(separator: " ").map(String.init)
        // The program's basename, so `/usr/bin/git` is refused like `git`.
        guard let program = words.first,
              let name = program.split(separator: "/", omittingEmptySubsequences: false).last,
              !Self.neverAllowlisted.contains(String(name))
        else { return false }
        return allowlistedCommandPrefixes.contains { prefix in
            let prefixWords = prefix.split(separator: " ").map(String.init)
            return !prefixWords.isEmpty && words.starts(with: prefixWords)
        }
    }
}
