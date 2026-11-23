import Foundation

/// Replays an `AgentScript`. Used by unit tests and UI tests.
///
/// Every `start`, `send` and `updateContext` runs the matching script steps in order
/// and then yields to the main actor a few times so a consumer of `events` has
/// applied the emitted events before the call returns.
@MainActor final class ScriptedAgentTransport: AgentTransport {
    private let script: AgentScript
    private var stream: AsyncStream<AgentTransportEvent>?
    private var continuation: AsyncStream<AgentTransportEvent>.Continuation?
    private var agentItemID: String?
    private var counter = 0

    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)?
    private(set) var sentTexts: [String] = []
    private(set) var contextUpdates: [String] = []
    private(set) var toolReplies: [String: AgentToolReply] = [:]
    private(set) var mcpApprovals: [String: Bool] = [:]
    private(set) var micMutedStates: [Bool] = []
    private(set) var sentToolResults: [String] = []
    private(set) var startCount = 0
    private(set) var startedDynamicVariables: [String: String]?
    private(set) var endCount = 0

    init(script: AgentScript) {
        self.script = script
    }

    var events: AsyncStream<AgentTransportEvent> {
        if let stream { return stream }
        let (stream, continuation) = AsyncStream.makeStream(of: AgentTransportEvent.self)
        self.stream = stream
        self.continuation = continuation
        return stream
    }

    func start(mode: AgentMode, dynamicVariables: [String: String]) async throws {
        startCount += 1
        startedDynamicVariables = dynamicVariables
        _ = events
        await run(.start, text: nil)
    }

    func end() async {
        endCount += 1
        continuation?.finish()
        continuation = nil
        stream = nil
    }

    func send(text: String) async throws {
        sentTexts.append(text)
        await run(.text, text: text)
    }

    func updateContext(_ text: String) async throws {
        contextUpdates.append(text)
        await run(.context, text: text)
    }

    struct ScriptedFailure: Error {}

    /// Test hooks: make the matching transport call throw.
    var failSetMicMuted = false
    var failSendToolResult = false

    func setMicMuted(_ muted: Bool) async throws {
        if failSetMicMuted { throw ScriptedFailure() }
        micMutedStates.append(muted)
    }

    /// Resolves a previously pending call. Immediate replies are recorded from the handler's return value.
    func sendToolResult(callID: String, reply: AgentToolReply) async throws {
        if failSendToolResult { throw ScriptedFailure() }
        toolReplies[callID] = reply
        sentToolResults.append(callID)
    }

    func answerMCPApproval(callID: String, approved: Bool) async throws { mcpApprovals[callID] = approved }

    private func run(_ trigger: AgentScript.Trigger, text: String?) async {
        for step in script.steps where step.on == trigger {
            if let match = step.match, let text, !text.localizedCaseInsensitiveContains(match) { continue }
            if step.match != nil, text == nil { continue }
            for emission in step.emit { await emit(emission, text: text ?? "") }
        }
        await settle()
    }

    private func emit(_ emission: AgentScript.Emission, text: String) async {
        let yield = { (event: AgentTransportEvent) in _ = self.continuation?.yield(event) }
        switch emission {
        case .phase(let phase): yield(.phase(phase))
        case .activity(let activity): yield(.activity(activity))
        case .agent(let body, let final):
            let id = agentItemID ?? nextID("agent")
            agentItemID = final ? nil : id
            yield(.transcript([.agent(id: id, text: body.replacingOccurrences(of: "{text}", with: text), isFinal: final)]))
        case .user(let body):
            yield(.transcript([.user(id: nextID("user"), text: body.replacingOccurrences(of: "{text}", with: text))]))
        case .toolCall(let id, let name, let arguments):
            await settle()
            let call = AgentToolCall(id: id, name: name, arguments: arguments.jsonData, expectsResponse: true)
            if let reply = await toolHandler?(call), reply != .pending { toolReplies[id] = reply }
        case .audioLevel(let level): yield(.audioLevel(level))
        case .mcpApproval(let id, let name, let summary):
            yield(.mcpApprovalRequested(AgentToolRecord(id: id, name: name, summary: summary, status: .awaitingApproval)))
        }
    }

    private func nextID(_ prefix: String) -> String {
        counter += 1
        return "script-\(prefix)-\(counter)"
    }

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
    }
}
