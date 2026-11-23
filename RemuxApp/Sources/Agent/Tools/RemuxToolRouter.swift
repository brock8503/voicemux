import Foundation

/// Removes secrets from text before it leaves the device. `AgentSecretRedactor` conforms.
protocol AgentOutputRedacting: Sendable {
    func scrub(_ text: String) -> String
}

/// How long a tool may run before the router stops waiting for it.
struct AgentToolTimeouts: Equatable, Sendable {
    var standard: Duration = .seconds(20)
    /// For tools that connect or wait for a command to finish.
    var long: Duration = .seconds(120)

    static let longRunningTools: Set<String> = ["run_command", "open_session"]

    func limit(for tool: String) -> Duration {
        Self.longRunningTools.contains(tool) ? long : standard
    }
}

/// Runs the agent's tool calls against the app.
///
/// `handle` resolves the tool, checks its arguments and preconditions, then
/// either runs it or, when `AgentApprovalPolicy` asks for it, records an
/// `AgentApprovalRequest` and returns `.pending`. Once the user answers,
/// `resolveApproval(id:approved:)` (or `approvals.resolve` then `execute`)
/// produces the reply for `AgentSession.resolvePendingTool`.
@MainActor final class RemuxToolRouter {
    let control: any RemuxAppControlling
    var policy: AgentApprovalPolicy
    let approvals: AgentApprovalCenter
    private let redactor: any AgentOutputRedacting
    private let timeouts: AgentToolTimeouts

    init(
        control: any RemuxAppControlling,
        policy: AgentApprovalPolicy,
        approvals: AgentApprovalCenter,
        redactor: any AgentOutputRedacting,
        timeouts: AgentToolTimeouts = AgentToolTimeouts()
    ) {
        self.control = control
        self.policy = policy
        self.approvals = approvals
        self.redactor = redactor
        self.timeouts = timeouts
    }

    func handle(_ call: AgentToolCall) async -> AgentToolReply {
        await route(call, checkingPolicy: true)
    }

    /// Runs `call` without consulting the approval policy, for calls the user approved.
    func execute(_ call: AgentToolCall) async -> AgentToolReply {
        await route(call, checkingPolicy: false)
    }

    /// Dequeues the request with `id` and returns the reply for it: the tool's
    /// result when approved, a user-rejected failure when declined, nil when
    /// no such request is waiting.
    func resolveApproval(id: String, approved: Bool) async -> AgentToolReply? {
        guard let request = approvals.resolve(id: id, approved: approved) else { return nil }
        guard approved else {
            return .failure(message: "The user declined \(request.toolName).", userRejected: true)
        }
        return await execute(request.call)
    }

    // MARK: Routing

    private func route(_ call: AgentToolCall, checkingPolicy: Bool) async -> AgentToolReply {
        let tools = RemuxToolCatalog.all(fullControl: policy.fullControlEnabled)
        guard let tool = tools.first(where: { $0.name == call.name }) else {
            if call.name == "tmux" {
                return Self.failure("The tmux tool is off. The user can turn on full control in Remux settings.")
            }
            return Self.failure(Self.unknownToolMessage(call.name, known: tools.map(\.name)))
        }
        let arguments: AgentToolArguments
        do {
            arguments = try AgentToolArguments(call.arguments)
        } catch {
            return Self.failure(Self.message(for: error))
        }
        if let problem = blocker(for: tool) {
            return Self.failure(problem.errorDescription ?? "")
        }
        if checkingPolicy, policy.requiresApproval(tool: tool, arguments: arguments) {
            do {
                approvals.enqueue(try Self.approvalRequest(for: call, arguments: arguments))
            } catch {
                return Self.failure(scrubbed(Self.message(for: error), for: tool))
            }
            return .pending
        }
        return await run(tool, arguments: arguments)
    }

    private func blocker(for tool: RemuxToolDefinition) -> AgentControlError? {
        switch control.screen {
        case .home:
            return tool.needsTerminal ? .noTerminal : nil
        case .terminal(let state):
            return tool.tmuxOnly && state.backend != .tmux ? .tmuxOnly : nil
        }
    }

    private func run(_ tool: RemuxToolDefinition, arguments: AgentToolArguments) async -> AgentToolReply {
        let control = self.control
        let handler = tool.handler
        let outcome = await Self.race(timeout: timeouts.limit(for: tool.name)) { () async -> Result<AgentToolOutput, Error> in
            do {
                return .success(try await handler(arguments, control))
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case nil:
            return Self.failure("\(tool.name) took too long and was stopped.")
        case .success(let output)?:
            let sent = tool.scrubsOutput ? output.mapStrings(redactor.scrub) : output
            return .result(sent.jsonString)
        case .failure(let error)?:
            return Self.failure(scrubbed(Self.message(for: error), for: tool))
        }
    }

    private func scrubbed(_ text: String, for tool: RemuxToolDefinition) -> String {
        tool.scrubsOutput ? redactor.scrub(text) : text
    }

    // MARK: Timeout

    /// Settles a race between an operation and a timer exactly once.
    @MainActor private final class Race<Value: Sendable> {
        private var continuation: CheckedContinuation<Value?, Never>?
        var work: Task<Void, Never>?
        var timer: Task<Void, Never>?

        init(_ continuation: CheckedContinuation<Value?, Never>) { self.continuation = continuation }

        func settle(_ value: Value?) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(returning: value)
            if value == nil { work?.cancel() } else { timer?.cancel() }
        }
    }

    /// `operation`'s value, or nil when `timeout` passes first. On timeout the
    /// operation's task is cancelled and its eventual value ignored, so a
    /// handler that ignores cancellation can't hold the reply.
    private static func race<Value: Sendable>(
        timeout: Duration,
        _ operation: @escaping @MainActor () async -> Value
    ) async -> Value? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            let race = Race(continuation)
            race.work = Task { @MainActor in
                let value = await operation()
                race.settle(value)
            }
            race.timer = Task { @MainActor in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                race.settle(nil)
            }
        }
    }

    // MARK: Approval requests

    /// The prompt for `call`. Reads the fields it shows with the same
    /// accessors the handler uses, so bad arguments fail before the user is asked.
    private static func approvalRequest(for call: AgentToolCall, arguments args: AgentToolArguments) throws -> AgentApprovalRequest {
        let title: String
        let detail: String
        var target: AgentApprovalTarget?
        switch call.name {
        case "type_text":
            title = try args.bool("submit", default: false) ? "Type text and press Enter" : "Type text"
            detail = try args.string("text")
        case "send_keys":
            let names = try args.strings("keys")
            _ = try names.map(AgentKeyParser.parse)
            title = "Send keys"
            detail = names.joined(separator: " ")
        case "run_command":
            title = "Run command"
            detail = try args.string("command")
            target = try args.stringIfPresent("pane").map(AgentApprovalTarget.pane)
        case "new_window":
            title = "Create a window"
            detail = try args.stringIfPresent("name") ?? ""
        case "split_pane":
            title = "Split the pane"
            detail = try args.string("direction")
        case "rename_window":
            let window = try args.string("window")
            title = "Rename window \(window)"
            detail = try args.string("name")
            target = .window(window)
        case "run_shortcut":
            title = "Run shortcut"
            detail = try args.string("name")
        case "update_settings":
            let change = try RemuxToolCatalog.settingsChange(args)
            title = "Change terminal settings"
            detail = [
                change.theme.map { "Theme \($0.displayName)" },
                change.fontSize.map { "Font size \(Int($0))" },
            ].compactMap { $0 }.joined(separator: ", ")
        case "close_pane":
            let pane = try args.string("pane")
            title = "Close pane"
            detail = pane
            target = .pane(pane)
        case "close_window":
            let window = try args.string("window")
            title = "Close window"
            detail = window
            target = .window(window)
        case "kill_session":
            title = "Kill session"
            detail = try args.string("session")
        case "disconnect":
            title = "Disconnect"
            detail = try args.stringIfPresent("session") ?? "The session on screen"
        case "tmux":
            title = "Run tmux command"
            detail = try RemuxToolCatalog.tmuxCommand(args)
        default:
            title = call.name
            detail = String(decoding: call.arguments, as: UTF8.self)
        }
        return AgentApprovalRequest(
            id: call.id, toolName: call.name, title: title, detail: detail,
            target: target, isMCP: false, call: call
        )
    }

    // MARK: Messages

    private static func failure(_ message: String) -> AgentToolReply {
        .failure(message: message, userRejected: false)
    }

    private static func message(for error: Error) -> String {
        switch error {
        case let error as AgentToolArgumentError: return error.errorDescription ?? error.localizedDescription
        case let error as AgentControlError: return error.errorDescription ?? error.localizedDescription
        default: return error.localizedDescription
        }
    }

    static func unknownToolMessage(_ name: String, known: [String]) -> String {
        let scored = known.map { ($0, editDistance(name, $0)) }
        if let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= max(3, name.count / 3) {
            return "Unknown tool \(name). Did you mean \(best.0)?"
        }
        return "Unknown tool \(name). Available tools: \(known.joined(separator: ", "))."
    }

    /// Levenshtein distance between `a` and `b`.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            previous = current
        }
        return previous[b.count]
    }
}
