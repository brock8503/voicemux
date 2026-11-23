import Foundation

/// Decides which tool calls wait for the user. Read and navigate tools never
/// do; destructive tools always do; act tools do unless the user lets the
/// agent type freely, or the call is `run_command` with an allowlisted command.
struct AgentApprovalPolicy: Equatable, Sendable {
    var typeFreely: Bool = false
    var fullControlEnabled: Bool = false
    var allowlistedCommandPrefixes: [String] = ["git status", "git diff", "git log", "ls", "pwd", "cat ", "xcodebuild test"]

    /// Shell syntax that could run a second command, substitute one, or
    /// redirect to a file. A command containing any of these is never allowlisted.
    private static let unsafeShellSyntax = [";", "&", "|", "`", "$(", ">", "<", "\n", "\r"]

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

    /// Whether `command` is one allowlisted command: it contains no chaining,
    /// substitution or redirection, and it is a prefix exactly or the prefix
    /// followed by a space and arguments (so `ls` allows `ls -la` but not `lsof`).
    func isAllowlisted(_ command: String) -> Bool {
        guard !Self.unsafeShellSyntax.contains(where: { command.contains($0) }) else { return false }
        let trimmed = command.trimmingCharacters(in: .whitespaces)
        return allowlistedCommandPrefixes.contains { prefix in
            let base = prefix.trimmingCharacters(in: .whitespaces)
            guard !base.isEmpty else { return false }
            return trimmed == base || trimmed.hasPrefix(base + " ")
        }
    }
}
