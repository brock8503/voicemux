import Foundation

/// Removes secrets from text before it leaves the device. `AgentSecretRedactor` conforms.
protocol AgentOutputRedacting: Sendable {
    func scrub(_ text: String) -> String
}

/// How long a tool may run before the router stops waiting for it.
struct AgentToolTimeouts: Equatable, Sendable {
    var standard: Duration = .seconds(20)
    /// For tools that connect or wait for a command to finish, and the most any call gets from its
    /// arrival, approval included. Under the 120 seconds ElevenLabs waits for a client tool.
    var long: Duration = .seconds(115)
    /// How long the live check of a pane's foreground program may take before it counts as not a shell.
    var foregroundCheck: Duration = .seconds(2)

    static let longRunningTools: Set<String> = ["run_command", "open_session"]

    func limit(for tool: String) -> Duration {
        Self.longRunningTools.contains(tool) ? long : standard
    }
}

/// A pending call the router failed because its approvals were cancelled.
struct AgentApprovalCancellation: Equatable, Sendable {
    let callID: String
    let reply: AgentToolReply
}

/// Runs the agent's tool calls against the app.
///
/// `handle` resolves the tool, checks its arguments and preconditions, then
/// either runs it or, when `AgentApprovalPolicy` asks for it, records an
/// `AgentApprovalRequest` and returns `.pending`. Once the user answers,
/// `resolveApproval(id:approved:)` (or `approvals.resolve` then `execute`)
/// produces the reply for `AgentSession.resolvePendingTool`.
///
/// Tools that act on the focused pane are pinned when they are queued: the
/// request's target is the pane focused at that moment, and `execute` runs
/// the call against that pane even if focus moved while the user decided.
/// Window tools are pinned the same way to the window's stable id, so a
/// window renamed or renumbered while the user decided can't take its place.
///
/// An allowlisted run_command that skips approval is checked once more just
/// before it is typed: the pane's foreground program is asked of tmux live,
/// and anything but a shell (or no answer within `timeouts.foregroundCheck`)
/// turns the call into an approval request
/// instead. When that request can't be built (no pane is focused), the call fails.
///
/// The agent waits a fixed time from when it sent a call. An approved call
/// gets what is left of `timeouts.long` from its arrival; with less than
/// `minimumBudget` left it fails without running, since nobody would read
/// its result.
///
/// Each call that gets as far as its handler is reported to `activity`: `begin` just before the handler
/// runs, with the target the control resolves from the final arguments (an approved call's pinned pane or
/// window included), and `end` once it has an outcome. A call waiting for approval is reported only when
/// it is approved and run. Tools without an `AgentActionVerb` are not reported.
@MainActor final class VoiceMuxToolRouter: ObservableObject {
    let control: any VoiceMuxAppControlling
    /// Published so the drawer's "type freely" switch follows it, including the reset when a conversation ends.
    @Published var policy: AgentApprovalPolicy
    let approvals: AgentApprovalCenter
    /// The calls this router runs, for the terminal to show.
    let activity: AgentActivityTracker
    private let redactor: any AgentOutputRedacting
    private let timeouts: AgentToolTimeouts
    /// The conversation now current, read when a call arrives and again before it is queued or run, or
    /// `noConversation` when none is connecting or live; a call is refused while that is so.
    /// `AgentApprovalCoordinator` points it at `AgentSession.conversation`.
    var currentConversation: @MainActor () -> Int = { 0 }

    /// What `currentConversation` returns once a conversation has ended or failed.
    static let noConversation = -1

    /// Act tools that work on the focused pane unless given one.
    static let focusedPaneTools: Set<String> = ["type_text", "send_keys", "run_command", "split_pane", "run_shortcut"]

    /// The least time an approved call is run with; less left than this and it was approved too late.
    static let minimumBudget: Duration = .seconds(5)

    static let approvedTooLateCommandMessage = "Approved too late to run within the agent's time limit. Ask again."

    /// Why a call pinned to a session is refused once another session is on screen.
    static let sessionSwitchedMessage = "You switched sessions while this was waiting. Ask again."

    /// Tools whose approval holds only in the session it was given in.
    static let sessionPinnedTools: Set<String> = focusedPaneTools.union([
        "close_pane", "close_window", "rename_window", "new_window", "disconnect", "kill_session", "tmux",
    ])

    init(
        control: any VoiceMuxAppControlling,
        policy: AgentApprovalPolicy,
        approvals: AgentApprovalCenter,
        redactor: any AgentOutputRedacting,
        timeouts: AgentToolTimeouts = AgentToolTimeouts(),
        activity: AgentActivityTracker? = nil
    ) {
        self.control = control
        self.policy = policy
        self.approvals = approvals
        self.activity = activity ?? AgentActivityTracker()
        self.redactor = redactor
        self.timeouts = timeouts
    }

    func handle(_ call: AgentToolCall) async -> AgentToolReply {
        await handle(call, conversation: currentConversation)
    }

    /// Handles `call` from a conversation other than the one `currentConversation` follows, such as the DEBUG
    /// SDK widget's session: `conversation` stamps the call when it arrives and is read again before the call
    /// is queued or run, refusing it once it says another or `noConversation`.
    func handle(_ call: AgentToolCall, conversation: @escaping @MainActor () -> Int) async -> AgentToolReply {
        await route(call, approved: nil, arrival: .now, conversation: conversation(), source: conversation)
    }

    /// Runs an approved request without consulting the approval policy, in
    /// the pane or window it was approved for, with the time left since it arrived.
    func execute(_ request: AgentApprovalRequest) async -> AgentToolReply {
        await route(
            request.call, approved: request, arrival: request.enqueuedAt, conversation: request.conversation,
            source: currentConversation)
    }

    /// Dequeues the request with `id` and returns the reply for it: the tool's
    /// result when approved, a user-rejected failure when declined, nil when
    /// no such request is waiting.
    func resolveApproval(id: String, approved: Bool) async -> AgentToolReply? {
        guard let request = approvals.resolve(id: id, approved: approved) else { return nil }
        VoiceMuxLog.info(.agent, "approval.answered", ["tool": request.toolName, "approved": approved])
        guard approved else {
            return .failure(message: "The user declined \(request.toolName).", userRejected: true)
        }
        return await execute(request)
    }

    /// Clears every waiting approval and returns a user-rejected failure for
    /// each call, for the owner to deliver. Call when the conversation ends.
    func cancelAllApprovals(reason: String) -> [AgentApprovalCancellation] {
        approvals.cancelAll(reason: reason).map {
            AgentApprovalCancellation(callID: $0.id, reply: .failure(message: reason, userRejected: true))
        }
    }

    // MARK: Routing

    static let conversationEndedMessage = "The conversation has ended."

    /// `conversation` is the one the call came from; once `source` says another is current the call is
    /// refused before it is queued or run.
    private func route(
        _ call: AgentToolCall,
        approved: AgentApprovalRequest?,
        arrival: ContinuousClock.Instant,
        conversation: Int,
        source: @MainActor () -> Int
    ) async -> AgentToolReply {
        let tools = VoiceMuxToolCatalog.all(fullControl: policy.fullControlEnabled)
        guard let tool = tools.first(where: { $0.name == call.name }) else {
            if call.name == "tmux" {
                return Self.failure("The tmux tool is off. The user can turn on full control in VoiceMux settings.")
            }
            return Self.failure(Self.unknownToolMessage(call.name, known: tools.map(\.name)))
        }
        var arguments: AgentToolArguments
        do {
            arguments = try AgentToolArguments(call.arguments)
        } catch {
            return Self.failure(Self.message(for: error))
        }
        if let problem = blocker(for: tool) {
            return Self.failure(problem.errorDescription ?? "")
        }
        // A `pane` of the wrong type is the agent's mistake to hear about, never a reason to use the focused pane.
        let paneCommand: String?
        do {
            paneCommand = try targetPaneCommand(arguments)
        } catch {
            return Self.failure(Self.message(for: error))
        }
        if let approved {
            if Self.sessionPinnedTools.contains(tool.name), currentScope != approved.scope {
                return Self.failure(Self.sessionSwitchedMessage)
            }
            switch approved.target {
            case .pane(let pane)?:
                guard paneExists(pane) else {
                    return Self.failure("The pane this was approved for no longer exists.")
                }
                if Self.focusedPaneTools.contains(tool.name) {
                    arguments = arguments.setting("pane", to: .string(pane))
                }
            case .window(let window)?:
                guard windowExists(window) else {
                    return Self.failure("The window this was approved for no longer exists.")
                }
                arguments = arguments.setting("window", to: .string(window))
            case nil:
                break
            }
        } else if policy.requiresApproval(tool: tool, arguments: arguments, paneCommand: paneCommand) {
            return enqueue(call, arguments: arguments, arrival: arrival, conversation: conversation, source: source)
        } else if tool.name == "run_command", !policy.typeFreely {
            // Allowlisted: the screen said the pane runs a shell. Ask again, live, and type only into
            // the pane that was asked about.
            let pane = try? targetPane(arguments)
            if let pane { arguments = arguments.setting("pane", to: .string(pane)) }
            let askedScope = currentScope
            guard case .answered(let live) = await liveForegroundCommand(pane) else {
                return Self.failure("\(tool.name) was cancelled.")
            }
            // The pane was asked about in the session on screen then; another session's pane can share its id.
            guard currentScope == askedScope else {
                return Self.failure(Self.sessionSwitchedMessage)
            }
            guard AgentApprovalPolicy.isShell(live) else {
                return enqueue(call, arguments: arguments, arrival: arrival, conversation: conversation, source: source)
            }
        }
        guard isCurrent(conversation, source: source) else {
            return Self.failure(Self.conversationEndedMessage)
        }
        return await run(tool, callID: call.id, arguments: arguments, approved: approved != nil, arrival: arrival)
    }

    /// Queues `call` for the user and returns `.pending`, or a failure when its prompt can't be built.
    private func enqueue(
        _ call: AgentToolCall,
        arguments: AgentToolArguments,
        arrival: ContinuousClock.Instant,
        conversation: Int,
        source: @MainActor () -> Int
    ) -> AgentToolReply {
        guard isCurrent(conversation, source: source) else {
            return Self.failure(Self.conversationEndedMessage)
        }
        var request: AgentApprovalRequest
        do {
            request = try approvalRequest(for: call, arguments: arguments)
        } catch {
            return Self.failure(redactor.scrub(Self.message(for: error)))
        }
        request.enqueuedAt = arrival
        request.conversation = conversation
        // A duplicate id only refuses this call; the earlier request stays
        // pending and must be answered through resolveApproval as usual.
        VoiceMuxLog.info(.agent, "approval.requested", ["tool": call.name])
        guard approvals.enqueue(request) else {
            return Self.failure("A tool call with id \(call.id) is already waiting for approval.")
        }
        return .pending
    }

    /// Whether `conversation`, the one a call came from, is still the one `source` says is connecting or live.
    private func isCurrent(_ conversation: Int, source: @MainActor () -> Int) -> Bool {
        conversation != Self.noConversation && conversation == source()
    }

    private func blocker(for tool: VoiceMuxToolDefinition) -> AgentControlError? {
        switch control.screen {
        case .home:
            return tool.needsTerminal ? .noTerminal : nil
        case .terminal:
            return nil
        }
    }

    /// The session on screen, nil on Home.
    private var currentScope: AgentApprovalScope? {
        guard case .terminal(let state) = control.screen else { return nil }
        return AgentApprovalScope(server: state.server, session: state.session)
    }

    /// The pane `arguments` target: its `pane`, else the focused pane; nil on Home. Throws when `pane`
    /// is not a string.
    private func targetPane(_ arguments: AgentToolArguments) throws -> String? {
        let named = try arguments.stringIfPresent("pane")
        guard case .terminal(let state) = control.screen else { return nil }
        return named ?? state.focusedPane
    }

    /// The foreground program of the pane `arguments` target, nil when the screen doesn't list it.
    private func targetPaneCommand(_ arguments: AgentToolArguments) throws -> String? {
        guard case .terminal(let state) = control.screen, let pane = try targetPane(arguments) else { return nil }
        return state.panes.first { $0.id == pane }?.command
    }

    private enum LiveCheck {
        /// The program tmux reports, nil when it doesn't answer within `timeouts.foregroundCheck`.
        case answered(String?)
        /// The caller was cancelled while waiting.
        case cancelled
    }

    /// The foreground program tmux reports for `pane` now.
    private func liveForegroundCommand(_ pane: String?) async -> LiveCheck {
        let control = self.control
        let outcome = await Self.race(timeout: timeouts.foregroundCheck) { await control.paneForegroundCommand(pane) }
        switch outcome {
        case .finished(let command): return .answered(command)
        case .timedOut: return .answered(nil)
        case .cancelled: return .cancelled
        }
    }

    private func paneExists(_ pane: String) -> Bool {
        guard case .terminal(let state) = control.screen else { return false }
        return state.panes.contains { $0.id == pane }
    }

    private func windowExists(_ window: String) -> Bool {
        guard case .terminal(let state) = control.screen else { return false }
        return state.windows.contains { $0.id == window }
    }

    /// The window `argument` names on screen, resolved as the control resolves it, for pinning.
    private func pinnedWindow(_ argument: String) throws -> AgentWindowSummary {
        guard case .terminal(let state) = control.screen else { throw AgentControlError.noTerminal }
        return try VoiceMuxAppControl.resolveWindow(argument, in: state.windows)
    }

    private func run(
        _ tool: VoiceMuxToolDefinition,
        callID: String,
        arguments: AgentToolArguments,
        approved: Bool,
        arrival: ContinuousClock.Instant
    ) async -> AgentToolReply {
        let control = self.control
        let handler = tool.handler
        var limit = timeouts.limit(for: tool.name)
        if approved {
            let remaining = timeouts.long - (ContinuousClock.now - arrival)
            guard remaining >= Self.minimumBudget else {
                if tool.name == "run_command" { return Self.failure(Self.approvedTooLateCommandMessage) }
                return Self.failure(
                    "\(tool.name) was approved too late to finish within the agent's time limit, so it didn't run. Ask again if it's still wanted."
                )
            }
            limit = min(limit, remaining)
        }
        let arguments = arguments.withBudget(limit)
        let reported = beginActivity(tool.name, callID: callID, arguments: arguments)
        let outcome = await Self.race(timeout: limit) { () async -> Result<AgentToolOutput, Error> in
            do {
                return .success(try await handler(arguments, control))
            } catch {
                return .failure(error)
            }
        }
        let reply = reply(for: outcome, tool: tool, limit: limit)
        // By name only: arguments and results can hold terminal content.
        let result = switch outcome {
        case .finished(.success): "ok"
        case .finished(.failure): "failed"
        case .timedOut: "timedOut"
        case .cancelled: "cancelled"
        }
        if case .finished(.failure(let error)) = outcome {
            VoiceMuxLog.warning(.agent, "tool.finished", [
                "tool": tool.name, "tier": tool.tier.rawValue, "result": result, "approved": approved,
                "elapsed_ms": Int((ContinuousClock.now - arrival) / .milliseconds(1)),
            ], error: error)
        } else {
            VoiceMuxLog.info(.agent, "tool.finished", [
                "tool": tool.name, "tier": tool.tier.rawValue, "result": result, "approved": approved,
                "elapsed_ms": Int((ContinuousClock.now - arrival) / .milliseconds(1)),
            ])
        }
        if reported {
            let succeeded = if case .result = reply { true } else { false }
            activity.end(callID: callID, succeeded: succeeded)
        }
        return reply
    }

    /// Reports `callID` to `activity` as starting, when its tool has a verb and a target, with its detail
    /// redacted. Returns whether it did.
    private func beginActivity(_ tool: String, callID: String, arguments: AgentToolArguments) -> Bool {
        guard let verb = AgentActionVerb.verb(for: tool, arguments: arguments),
              let target = control.resolveTarget(tool: tool, arguments: arguments)
        else { return false }
        // Read out by VoiceOver, so a secret in a command is scrubbed as its output is, whole and then cut.
        let detail = AgentActionVerb.detail(for: tool, arguments: arguments)
            .map { AgentActionVerb.shortened(redactor.scrub($0)) }
        activity.begin(callID: callID, tool: tool, verb: verb, target: target, detail: detail)
        return true
    }

    private func reply(
        for outcome: RaceOutcome<Result<AgentToolOutput, Error>>,
        tool: VoiceMuxToolDefinition,
        limit: Duration
    ) -> AgentToolReply {
        switch outcome {
        case .timedOut:
            return Self.failure(Self.timeoutMessage(tool: tool.name, tier: tool.tier, limit: limit))
        case .cancelled:
            guard Self.isSideEffecting(tool: tool.name, tier: tool.tier) else {
                return Self.failure("\(tool.name) was cancelled.")
            }
            return Self.failure("\(tool.name) was cancelled. It may already have happened. Call read_pane to check before retrying.")
        case .finished(.success(let output)):
            // Every tool's output is scrubbed: window names, paths and commands can hold secrets too.
            let sent = output.mapStrings(redactor.scrub)
            guard let json = try? sent.jsonString() else {
                return Self.failure("\(tool.name) produced a result that couldn't be encoded.")
            }
            return .result(json)
        case .finished(.failure(let error)):
            return Self.failure(redactor.scrub(Self.message(for: error)))
        }
    }

    /// Read tools were simply stopped. Anything that changes state may have
    /// done so already, so the model is told to look before retrying.
    static func isSideEffecting(tool: String, tier: AgentToolTier) -> Bool {
        tier == .act || tier == .destructive || tool == "open_session"
    }

    static func timeoutMessage(tool: String, tier: AgentToolTier, limit: Duration) -> String {
        guard isSideEffecting(tool: tool, tier: tier) else { return "\(tool) took too long and was stopped." }
        let (seconds, attoseconds) = limit.components
        let shown = attoseconds == 0
            ? "\(seconds)"
            : String(format: "%g", Double(seconds) + Double(attoseconds) / 1e18)
        return "\(tool) didn't finish within \(shown) seconds. It may still be running. Call read_pane to check before retrying."
    }

    // MARK: Timeout

    private enum RaceOutcome<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut
        case cancelled
    }

    /// Settles a race between an operation, a timer and the caller's
    /// cancellation exactly once.
    @MainActor private final class Race<Value: Sendable> {
        private var continuation: CheckedContinuation<RaceOutcome<Value>, Never>?
        private var early: RaceOutcome<Value>?
        private var isSettled = false
        private var work: Task<Void, Never>?
        private var timer: Task<Void, Never>?

        func start(
            _ continuation: CheckedContinuation<RaceOutcome<Value>, Never>,
            timeout: Duration,
            operation: @escaping @MainActor () async -> Value
        ) {
            if let early {
                continuation.resume(returning: early)
                return
            }
            self.continuation = continuation
            work = Task { @MainActor in
                let value = await operation()
                self.settle(.finished(value))
            }
            timer = Task { @MainActor in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self.settle(.timedOut)
            }
        }

        func settle(_ outcome: RaceOutcome<Value>) {
            guard !isSettled else { return }
            isSettled = true
            guard let continuation else {
                early = outcome
                return
            }
            self.continuation = nil
            continuation.resume(returning: outcome)
            timer?.cancel()
            if case .finished = outcome { return }
            work?.cancel()
        }
    }

    /// `operation`'s value, or `.timedOut` when `timeout` passes first, or
    /// `.cancelled` when the caller's task is cancelled. Either way the
    /// operation's task is cancelled and its eventual value ignored, so a
    /// handler that ignores cancellation can't hold the reply.
    private static func race<Value: Sendable>(
        timeout: Duration,
        _ operation: @escaping @MainActor () async -> Value
    ) async -> RaceOutcome<Value> {
        let race = Race<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<RaceOutcome<Value>, Never>) in
                race.start(continuation, timeout: timeout, operation: operation)
            }
        } onCancel: {
            Task { @MainActor in race.settle(.cancelled) }
        }
    }

    // MARK: Approval requests

    /// The prompt for `call`. Reads the fields it shows with the same
    /// validators the handler uses, so bad arguments fail before the user is
    /// asked. Focused-pane tools without a `pane` argument are pinned to the
    /// pane focused now; window tools to the stable id of the window their
    /// `window` argument names now, which must exist.
    private func approvalRequest(for call: AgentToolCall, arguments args: AgentToolArguments) throws -> AgentApprovalRequest {
        let title: String
        let detail: String
        /// Set when `detail` is already escaped, so quoted parts keep their quotes unambiguous.
        var escapedDetail: String?
        var target = try args.stringIfPresent("pane").map(AgentApprovalTarget.pane)
        switch call.name {
        case "type_text":
            title = try args.bool("submit", default: false) ? "Type text and press Enter" : "Type text"
            detail = try VoiceMuxToolCatalog.typedText(args)
        case "send_keys":
            _ = try VoiceMuxToolCatalog.keys(args)
            title = "Send keys"
            detail = try args.strings("keys").joined(separator: " ")
        case "run_command":
            title = "Run command"
            detail = try VoiceMuxToolCatalog.commandLine(args)
        case "new_window":
            title = "Create a window"
            detail = try args.stringIfPresent("name") ?? ""
        case "split_pane":
            title = "Split the pane"
            detail = try VoiceMuxToolCatalog.direction(args).rawValue
        case "rename_window":
            let window = try pinnedWindow(try args.string("window"))
            title = "Rename window"
            detail = ""
            escapedDetail = "\(Self.describeQuoted(window)) → \(Self.quoted(try args.string("name")))"
            target = .window(window.id)
        case "run_shortcut":
            title = "Run shortcut"
            detail = try args.string("name")
            // A tmux alias's label is the server's to write, so the card shows what it sends, as its detail view
            // does: every character that wouldn't show written out.
            if let alias = control.tmuxAlias(forShortcut: detail) {
                let action = alias.sends ? "sends" : "puts in the draft"
                escapedDetail = "tmux alias \(Self.escapingNonPrintables(alias.name)) \(action): \(alias.visibleSourceText)"
            }
        case "update_settings":
            let change = try VoiceMuxToolCatalog.settingsChange(args)
            title = "Change terminal settings"
            detail = [
                change.theme.map { "Theme \($0.displayName)" },
                change.fontSize.map { "Font size \(Int($0))" },
            ].compactMap { $0 }.joined(separator: ", ")
        case "close_pane":
            let pane = try args.string("pane")
            title = "Close pane"
            detail = pane
        case "close_window":
            let window = try pinnedWindow(try args.string("window"))
            title = "Close window"
            detail = ""
            escapedDetail = Self.describeQuoted(window)
            target = .window(window.id)
        case "kill_session":
            title = "Kill session"
            detail = try args.string("session")
        case "disconnect":
            title = "Disconnect"
            detail = try args.stringIfPresent("session") ?? "The session on screen"
        case "tmux":
            let command = try VoiceMuxToolCatalog.tmuxCommand(args)
            if case .denied(let reason) = TmuxEscapeHatchPolicy.check(command) {
                throw AgentControlError.failed(reason)
            }
            title = "Run tmux command"
            detail = command
        default:
            title = call.name
            detail = String(decoding: call.arguments, as: UTF8.self)
        }
        if target == nil, Self.focusedPaneTools.contains(call.name) {
            guard case .terminal(let state) = control.screen, let focused = state.focusedPane else {
                throw AgentControlError.failed("No pane is focused. Call focus_pane first.")
            }
            target = .pane(focused)
        }
        return AgentApprovalRequest(
            id: call.id, toolName: call.name, title: Self.escapingNonPrintables(title),
            detail: escapedDetail ?? Self.escapingNonPrintables(detail), target: target,
            scope: Self.sessionPinnedTools.contains(call.name) ? currentScope : nil, isMCP: false, call: call
        )
    }

    /// `window` for an approval prompt: its index, its name escaped and in double quotes, and its id, as
    /// `1 "x (@5)" (@2)`, so a name can't pass for an index or id.
    static func describeQuoted(_ window: AgentWindowSummary) -> String {
        [window.index.map(String.init), quoted(window.name), "(\(escapingNonPrintables(window.id)))"]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// `text` escaped by `escapingNonPrintables`, its double quotes escaped too, in double quotes.
    static func quoted(_ text: String) -> String {
        "\"" + escapingNonPrintables(text).replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// `text` with backslashes doubled and every control or format character
    /// written as an escape (`\n`, `\r`, `\t`, `\u{1B}`), so a prompt shows
    /// exactly what will be sent and nothing can hide in it.
    static func escapingNonPrintables(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator:
                    out += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
                default:
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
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
