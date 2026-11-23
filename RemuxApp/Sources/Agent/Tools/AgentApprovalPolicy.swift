import Foundation

/// Decides which tool calls wait for the user. Read and navigate tools never
/// do; destructive tools always do; act tools do unless the user lets the
/// agent type freely, or the call is `run_command` with an allowlisted command.
struct AgentApprovalPolicy: Equatable, Sendable {
    var typeFreely: Bool = false
    var fullControlEnabled: Bool = false
    /// Commands that may run without approval, matched word by word. Build
    /// commands are left out on purpose: they run arbitrary project scripts.
    var allowlistedCommandPrefixes: [String] = ["git status", "git diff", "git log", "ls", "pwd", "cat "]

    func requiresApproval(tool: RemuxToolDefinition, arguments: AgentToolArguments) -> Bool {
        switch tool.tier {
        case .read, .navigate:
            return false
        case .destructive:
            return true
        case .act:
            if typeFreely { return false }
            if tool.name == "run_command", let command = try? arguments.string("command") {
                return !isAllowlisted(command)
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

    /// Git options that write files, run programs or change git's own setup.
    /// Long options are matched by prefix because git accepts abbreviations.
    private static let refusedGitOptionPrefixes = [
        "--out", "--ext", "--tex", "--exec", "--pag", "-c", "-C", "-p",
    ]

    /// Path fragments `cat` may not name, compared without case.
    private static let secretPathFragments = [
        ".ssh", ".aws", ".gnupg", ".netrc", ".env", "id_", "credentials", "secret", "token", ".pem", ".key",
    ]

    /// Whether `command` may run without approval. Every character must be
    /// printable ASCII with no shell syntax; the words must start with an
    /// allowlisted prefix; and the program's own rule must pass: `git` only
    /// as status, diff or log without file-writing or program-running
    /// options, `cat` with at least one argument and no secret-looking path,
    /// `ls` and `pwd` with any remaining arguments.
    func isAllowlisted(_ command: String) -> Bool {
        let printable = command.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) }
        guard printable, !command.contains(where: Self.shellSyntax.contains) else { return false }
        let words = command.split(separator: " ").map(String.init)
        let matchesPrefix = allowlistedCommandPrefixes.contains { prefix in
            let prefixWords = prefix.split(separator: " ").map(String.init)
            return !prefixWords.isEmpty && words.starts(with: prefixWords)
        }
        guard matchesPrefix, let program = words.first else { return false }
        let arguments = Array(words.dropFirst())
        switch program {
        case "git":
            guard let subcommand = arguments.first, ["status", "diff", "log"].contains(subcommand) else { return false }
            return !arguments.dropFirst().contains { argument in
                Self.refusedGitOptionPrefixes.contains { argument.hasPrefix($0) }
            }
        case "cat":
            guard !arguments.isEmpty else { return false }
            return !arguments.contains { argument in
                let lowered = argument.lowercased()
                return Self.secretPathFragments.contains { lowered.contains($0) }
            }
        default:
            return true
        }
    }
}
