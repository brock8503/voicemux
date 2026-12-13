import Combine
import ElevenLabs
import Foundation

/// The production `AgentTransport`, over the ElevenLabs SDK's `ConversationClient`.
///
/// Each transport owns one client for one conversation. It mirrors the client's published
/// state into `events`: `state` as `.phase`, `agentState` as `.activity`, `chatHistory` as
/// `.transcript`, MCP calls awaiting approval as `.mcpApprovalRequested`, and the agent's
/// output audio (voice mode) as `.audioLevel` and the microphone's as `.micLevel`, each at most about 30 times per
/// second.
///
/// Transcript reconciliation with `AgentSession`: tool items use the call ID and
/// `AgentToolSummary.format`, as the session's own records do, and the transport keeps
/// each call's status in step with the replies it delivers, so the session's upsert
/// replaces a record with an equal one. User messages typed through `send(text:)` are
/// left out because the session already shows them as local items. Every record of an MCP
/// call, its history item included, goes by `AgentMCP.recordID` of the call id, so it never
/// collides with a client tool call of the same id; statuses and summaries of MCP calls are
/// kept under that record id too.
@MainActor final class ElevenLabsAgentTransport: AgentTransport {
    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)?
    /// Test seam for the SDK's MCP approval call (call id, approved); nil in production.
    var mcpApprovalSender: (@MainActor (String, Bool) async throws -> Void)?

    private let configuration: AgentConfiguration
    private let credentials: any AgentCredentialStore
    private let tokenProvider: AgentTokenProvider
    private let makeClient: @MainActor (ConversationCallbacks) -> ConversationClient

    private var client: ConversationClient?
    /// Set by `end()`. `start` checks it after each suspension so an `end()` that lands while
    /// `start` is waiting never leaves a conversation running.
    private var isEnded = false
    private var subscriptions = Set<AnyCancellable>()
    private var levelObserver: AgentAudioLevelObserver?
    private var micLevelObserver: AgentAudioLevelObserver?
    private var stream: AsyncStream<AgentTransportEvent>?
    private var continuation: AsyncStream<AgentTransportEvent>.Continuation?

    private var history: [AgentHistoryEntry] = []
    private var historyReader = AgentHistoryReader()
    /// Shows the agent's replies as they are spoken; voice conversations only.
    private var reveal: AgentReplyReveal?
    private var toolStatuses: [String: AgentToolStatus] = [:]
    private var toolSummaries: [String: String] = [:]
    private var toolExpectsResponse: [String: Bool] = [:]
    private var announcedApprovals: Set<String> = []
    /// The agent's call ids of the MCP calls seen so far.
    private var mcpCallIDs: Set<String> = []
    /// The tool name of each MCP call, by record id.
    private var mcpToolNames: [String: String] = [:]

    /// `makeClient` is a test seam; production uses the default.
    init(
        configuration: AgentConfiguration,
        credentials: any AgentCredentialStore,
        tokenProvider: AgentTokenProvider,
        makeClient: @escaping @MainActor (ConversationCallbacks) -> ConversationClient = { ConversationClient(callbacks: $0) }
    ) {
        self.configuration = configuration
        self.credentials = credentials
        self.tokenProvider = tokenProvider
        self.makeClient = makeClient
    }

    var events: AsyncStream<AgentTransportEvent> {
        if let stream { return stream }
        let (stream, continuation) = AsyncStream.makeStream(of: AgentTransportEvent.self)
        self.stream = stream
        self.continuation = continuation
        return stream
    }

    // MARK: - AgentTransport

    func start(mode: AgentMode, dynamicVariables: [String: String]) async throws {
        _ = events
        try checkNotEnded()
        let secret = configuration.tokenEndpoint == nil ? nil : try await credentials.appSecret()
        try checkNotEnded()
        if mode == .voice {
            reveal = AgentReplyReveal()
            reveal?.onChange = { [weak self] items in self?.yield(.transcript(items)) }
        }
        let client = makeClient(makeCallbacks())
        self.client = client
        observe(client)
        let config = ConversationConfig(dynamicVariables: dynamicVariables.mapValues { .string($0) })
        switch mode {
        case .voice:
            let observer = AgentAudioLevelObserver { [weak self] level in
                Task { @MainActor in self?.yield(.audioLevel(level)) }
            }
            levelObserver = observer
            client.addAgentAudioObserver(observer)
            let mic = AgentAudioLevelObserver { [weak self] level in
                Task { @MainActor in self?.yield(.micLevel(level)) }
            }
            micLevelObserver = mic
            client.addMicAudioObserver(mic)
            _ = try await client.startVoiceConversation(voiceAuth(appSecret: secret), config: config)
        case .text:
            _ = try await client.startTextOnlyConversation(textAuth(appSecret: secret), config: config)
        }
        // `end()` during the SDK start already ended this client's session; make sure, then report it.
        if isEnded {
            await client.endConversation()
            throw CancellationError()
        }
    }

    func end() async {
        isEnded = true
        subscriptions.removeAll()
        if let client {
            if let levelObserver { client.removeAgentAudioObserver(levelObserver) }
            if let micLevelObserver { client.removeMicAudioObserver(micLevelObserver) }
            await client.endConversation()
        }
        client = nil
        levelObserver = nil
        micLevelObserver = nil
        reveal?.finish()
        reveal = nil
        continuation?.finish()
        continuation = nil
        stream = nil
    }

    func send(text: String) async throws {
        try await requireClient().sendMessage(text)
    }

    func updateContext(_ text: String) async throws {
        try await requireClient().updateContext(text)
    }

    func setMicMuted(_ muted: Bool) async throws {
        try await requireClient().setMicMuted(muted)
    }

    func pauseAgentSpeech(_ paused: Bool) async throws {
        let client = try requireClient()
        // Muted first, so nothing more is heard while the interruption reaches the agent.
        client.setAgentMuted(paused)
        if paused {
            reveal?.interrupt()
            try? await client.interruptAgent()
        }
    }

    func sendToolResult(callID: String, reply: AgentToolReply) async throws {
        let client = try requireClient()
        setToolStatus(callID, reply.toolStatus)
        guard toolExpectsResponse[callID] ?? true else {
            client.markToolCallCompleted(callID)
            return
        }
        guard let event = Self.toolResultEvent(callID: callID, reply: reply) else { return }
        try await client.sendToolResult(event)
    }

    func answerMCPApproval(callID: String, approved: Bool) async throws {
        if let mcpApprovalSender {
            try await mcpApprovalSender(callID, approved)
        } else {
            try await requireClient().sendMCPToolApproval(toolCallId: callID, isApproved: approved)
        }
        setToolStatus(AgentMCP.recordID(callID), approved ? .running : .denied)
    }

    // MARK: - Client tools

    /// The SDK handler for every client tool: forwards the call to `toolHandler` and
    /// delivers the returned reply through the SDK.
    func makeClientToolHandler() -> ClientToolHandler {
        { [weak self] event in
            guard let self else { throw ClientToolError("The conversation has ended.") }
            return try await self.handleClientToolCall(event)
        }
    }

    private func handleClientToolCall(_ event: ClientToolCallEvent) async throws -> ClientToolReply {
        let call = AgentToolCall(
            id: event.toolCallId,
            name: event.toolName,
            arguments: event.parametersData,
            expectsResponse: event.expectsResponse)
        toolSummaries[call.id] = AgentToolSummary.format(name: call.name, arguments: call.arguments)
        toolExpectsResponse[call.id] = call.expectsResponse
        toolStatuses[call.id] = .running
        let reply = await toolHandler?(call) ?? .failure(message: "Tools are unavailable.", userRejected: false)
        setToolStatus(call.id, reply.toolStatus)
        return try Self.clientReply(for: reply)
    }

    // MARK: - State mapping

    static func phase(from state: ConversationState) -> AgentPhase {
        switch state {
        case .idle: return .idle
        case .connecting: return .connecting
        case .connected: return .live
        case .ended(let reason): return .ended(reason: endReasonText(reason))
        case .error(let error): return .failed(message: error.localizedDescription)
        }
    }

    /// A failed conversation's error, at error level: by case and code, never the SDK's message, which can quote
    /// the server's words.
    static func logFailure(of state: ConversationState) {
        guard case .error(let error) = state else { return }
        VoiceMuxLog.error(.agent, "conversation.failed", error: error)
    }

    static func activity(from state: AgentState) -> AgentActivity {
        switch state {
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return .speaking
        }
    }

    /// User-facing text. The SDK's detail messages are meant for logs, so they are not shown.
    private static func endReasonText(_ reason: EndReason) -> String? {
        switch reason {
        case .userEnded: return nil
        case .agentEnded: return AgentCheckIn.agentHungUp
        case .error: return "The conversation ended because of a connection error."
        }
    }

    // MARK: - Private

    private func checkNotEnded() throws {
        if isEnded { throw CancellationError() }
    }

    private func requireClient() throws -> ConversationClient {
        guard let client else { throw ConversationError.notConnected }
        return client
    }

    private func yield(_ event: AgentTransportEvent) {
        continuation?.yield(event)
    }

    private func voiceAuth(appSecret: String?) -> ConversationAuth.Voice {
        guard configuration.tokenEndpoint != nil else { return .publicAgent(id: configuration.agentID) }
        let provider = tokenProvider
        let configuration = configuration
        return .conversationToken { try await provider.token(for: configuration, appSecret: appSecret) }
    }

    private func textAuth(appSecret: String?) -> ConversationAuth.TextOnly {
        guard configuration.tokenEndpoint != nil else { return .publicAgent(id: configuration.agentID) }
        let provider = tokenProvider
        let configuration = configuration
        return .signedWebSocketURL(mint: {
            let credentials = try await provider.credentials(for: configuration, appSecret: appSecret)
            guard let url = credentials.signedURL else { throw AgentConfigurationError.noSignedURL }
            return url
        })
    }

    private func makeCallbacks() -> ConversationCallbacks {
        var callbacks = ConversationCallbacks()
        callbacks.onUnhandledClientToolCall = makeClientToolHandler()
        // The SDK calls this from its main-actor event handling.
        callbacks.onAgentToolResponse = { [weak self] event in
            MainActor.assumeIsolated { self?.recordToolResponse(callID: event.toolCallId, isError: event.isError) }
        }
        callbacks.onAudioAlignment = { [weak self] alignment in
            let speech = AgentSpeechAlignment(
                chars: alignment.chars,
                startTimesMs: alignment.charStartTimesMs,
                durationsMs: alignment.charDurationsMs)
            MainActor.assumeIsolated { self?.reveal?.receive(speech) }
        }
        callbacks.onInterruption = { [weak self] _ in MainActor.assumeIsolated { self?.reveal?.interrupt() } }
        return callbacks
    }

    /// `@Published` emits on the main actor from `willSet`, so each sink uses the value it is given.
    private func observe(_ client: ConversationClient) {
        client.$state.dropFirst().sink { [weak self] state in
            MainActor.assumeIsolated {
                Self.logFailure(of: state)
                self?.yield(.phase(Self.phase(from: state)))
            }
        }.store(in: &subscriptions)
        client.$agentState.sink { [weak self] state in
            MainActor.assumeIsolated {
                self?.reveal?.activityChanged(Self.activity(from: state))
                self?.yield(.activity(Self.activity(from: state)))
            }
        }.store(in: &subscriptions)
        client.$chatHistory.sink { [weak self] items in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.history = self.historyReader.entries(from: items.compactMap(Self.historyItem))
                self.emitTranscript()
            }
        }.store(in: &subscriptions)
        client.$mcpToolCalls.sink { [weak self] calls in
            MainActor.assumeIsolated { self?.apply(calls.map(MCPCall.init)) }
        }.store(in: &subscriptions)
    }

    /// Glue over the SDK's history items, whose initializers are internal, so it is not unit-tested;
    /// `AgentHistoryReader` reads them.
    private static func historyItem(_ item: any ChatHistoryItem) -> AgentHistoryItem? {
        if let message = item.message {
            let read = AgentHistoryMessage(
                id: message.id, text: message.content, isFinal: message.isFinal, eventID: message.eventId)
            return message.role == .user ? .user(read) : .agent(read)
        }
        return item.toolCall.map { .tool(id: $0.id, callID: $0.toolCallId, name: $0.toolName) }
    }

    private func emitTranscript() {
        guard !history.isEmpty else { return }
        let entries = (reveal?.shown(history) ?? history).map { entry in
            guard case .tool(let callID, let name) = entry.kind, mcpCallIDs.contains(callID) else { return entry }
            return AgentHistoryEntry(id: entry.id, kind: .tool(callID: AgentMCP.recordID(callID), name: name))
        }
        yield(.transcript(AgentTranscriptMapper.map(entries, toolStatuses: toolStatuses, toolSummaries: toolSummaries)))
    }

    private func setToolStatus(_ callID: String, _ status: AgentToolStatus) {
        toolStatuses[callID] = status
        if let record = toolRecord(callID) { yield(.transcript([.tool(record)])) }
    }

    /// A record for a call the session already shows: a client call in the history (by call id), or an MCP
    /// call (by record id).
    private func toolRecord(_ callID: String) -> AgentToolRecord? {
        let name: String? = mcpToolNames[callID] ?? history.lazy.compactMap { entry -> String? in
            if case .tool(callID, let name) = entry.kind, !self.mcpCallIDs.contains(callID) { return name }
            return nil
        }.first
        guard let name else { return nil }
        return AgentToolRecord(
            id: callID,
            name: name,
            summary: toolSummaries[callID] ?? "",
            status: toolStatuses[callID] ?? .running)
    }

    /// A response for a tool that never reached the client handler (a server or system tool).
    private func recordToolResponse(callID: String, isError: Bool) {
        let key = mcpCallIDs.contains(callID) ? AgentMCP.recordID(callID) : callID
        guard toolStatuses[key] == nil else { return }
        toolStatuses[key] = isError ? .failed("The tool failed.") : .done
        emitTranscript()
    }

    /// What the transport reads of an SDK `MCPToolCallEvent`, whose initializer is internal to the SDK.
    struct MCPCall: Equatable {
        let id: String
        let name: String
        let arguments: Data
        let state: MCPToolCallEvent.State
        let errorMessage: String?

        init(id: String, name: String, arguments: Data, state: MCPToolCallEvent.State, errorMessage: String? = nil) {
            self.id = id
            self.name = name
            self.arguments = arguments
            self.state = state
            self.errorMessage = errorMessage
        }

        init(_ event: MCPToolCallEvent) {
            self.init(
                id: event.toolCallId, name: event.toolName, arguments: event.parametersData, state: event.state,
                errorMessage: event.errorMessage)
        }
    }

    /// Mirrors the SDK's MCP calls: a call newly awaiting approval as `.mcpApprovalRequested`, every other
    /// change of status as a transcript record under the call's record id.
    func apply(_ calls: [MCPCall]) {
        var updates: [AgentTranscriptItem] = []
        for call in calls {
            let id = AgentMCP.recordID(call.id)
            mcpCallIDs.insert(call.id)
            mcpToolNames[id] = call.name
            toolSummaries[id] = AgentToolSummary.format(name: call.name, arguments: call.arguments)
            let current = toolStatuses[id]
            switch call.state {
            case .awaitingApproval:
                guard !announcedApprovals.contains(id) else { continue }
                announcedApprovals.insert(id)
                toolStatuses[id] = .awaitingApproval
                yield(.mcpApprovalRequested(AgentMCPApproval(
                    call: AgentToolCall(id: call.id, name: call.name, arguments: call.arguments, expectsResponse: true))))
                continue
            case .loading:
                if current == nil { toolStatuses[id] = .running }
            case .success:
                if current != .denied { toolStatuses[id] = .done }
            case .failure:
                if current != .denied { toolStatuses[id] = .failed(call.errorMessage ?? "The tool failed.") }
            }
            guard toolStatuses[id] != current || current == nil else { continue }
            updates.append(.tool(AgentToolRecord(
                id: id,
                name: call.name,
                summary: toolSummaries[id] ?? "",
                status: toolStatuses[id] ?? .running)))
        }
        if !updates.isEmpty { yield(.transcript(updates)) }
    }
}
