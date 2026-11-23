import AVFoundation
import Combine
import ElevenLabs
import Foundation
import Synchronization

/// The production `AgentTransport`, over the ElevenLabs SDK's `ConversationClient`.
///
/// Each transport owns one client for one conversation. It mirrors the client's published
/// state into `events`: `state` as `.phase`, `agentState` as `.activity`, `chatHistory` as
/// `.transcript`, MCP calls awaiting approval as `.mcpApprovalRequested`, and the agent's
/// output audio (voice mode) as `.audioLevel`, at most about 30 times per second.
///
/// Transcript reconciliation with `AgentSession`: tool items use the call ID and
/// `AgentToolSummary.format`, as the session's own records do, and the transport keeps
/// each call's status in step with the replies it delivers, so the session's upsert
/// replaces a record with an equal one. User messages typed through `send(text:)` are
/// left out because the session already shows them as local items.
@MainActor final class ElevenLabsAgentTransport: AgentTransport {
    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)?

    private let configuration: AgentConfiguration
    private let credentials: any AgentCredentialStore
    private let tokenProvider: AgentTokenProvider

    private var client: ConversationClient?
    private var subscriptions = Set<AnyCancellable>()
    private var levelObserver: AgentAudioLevelObserver?
    private var stream: AsyncStream<AgentTransportEvent>?
    private var continuation: AsyncStream<AgentTransportEvent>.Continuation?

    private var history: [AgentHistoryEntry] = []
    private var toolStatuses: [String: AgentToolStatus] = [:]
    private var toolSummaries: [String: String] = [:]
    private var toolExpectsResponse: [String: Bool] = [:]
    private var announcedApprovals: Set<String> = []

    init(configuration: AgentConfiguration, credentials: any AgentCredentialStore, tokenProvider: AgentTokenProvider) {
        self.configuration = configuration
        self.credentials = credentials
        self.tokenProvider = tokenProvider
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
        let secret = configuration.tokenEndpoint == nil ? nil : try await credentials.appSecret()
        let client = ConversationClient(callbacks: makeCallbacks())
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
            _ = try await client.startVoiceConversation(voiceAuth(appSecret: secret), config: config)
        case .text:
            _ = try await client.startTextOnlyConversation(textAuth(appSecret: secret), config: config)
        }
    }

    func end() async {
        subscriptions.removeAll()
        if let client {
            if let levelObserver { client.removeAgentAudioObserver(levelObserver) }
            await client.endConversation()
        }
        client = nil
        levelObserver = nil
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
        try await requireClient().sendMCPToolApproval(toolCallId: callID, isApproved: approved)
        setToolStatus(callID, approved ? .running : .denied)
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

    /// Maps an `AgentToolReply` to the SDK reply a `ClientToolHandler` returns or throws.
    static func clientReply(for reply: AgentToolReply) throws -> ClientToolReply {
        switch reply {
        case .result(let text): return .result(text)
        case .pending: return .pending
        case .failure(let message, userRejected: true): throw ClientToolError(message, errorType: .userRejected)
        case .failure(let message, userRejected: false): throw ClientToolError(message)
        }
    }

    /// The SDK event that answers a pending call, or nil when the reply is still `.pending`.
    static func toolResultEvent(callID: String, reply: AgentToolReply) -> ClientToolResultEvent? {
        switch reply {
        case .result(let text):
            return ClientToolResultEvent(toolCallId: callID, result: text)
        case .pending:
            return nil
        case .failure(let message, let userRejected):
            return ClientToolResultEvent(
                toolCallId: callID,
                result: message,
                isError: true,
                errorType: userRejected ? .userRejected : nil)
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
        case .agentEnded: return "The agent ended the conversation."
        case .error: return "The conversation ended because of a connection error."
        }
    }

    // MARK: - Private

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
            guard let url = credentials.signedURL else { throw AgentConfigurationError.tokenRequestFailed(status: nil) }
            return url
        })
    }

    private func makeCallbacks() -> ConversationCallbacks {
        var callbacks = ConversationCallbacks()
        callbacks.onUnhandledClientToolCall = makeClientToolHandler()
        callbacks.onAgentToolResponse = { [weak self] event in
            let callID = event.toolCallId
            let isError = event.isError
            Task { @MainActor in self?.recordToolResponse(callID: callID, isError: isError) }
        }
        return callbacks
    }

    /// `@Published` emits on the main actor from `willSet`, so each sink uses the value it is given.
    private func observe(_ client: ConversationClient) {
        client.$state.dropFirst().sink { [weak self] state in
            MainActor.assumeIsolated { self?.yield(.phase(Self.phase(from: state))) }
        }.store(in: &subscriptions)
        client.$agentState.sink { [weak self] state in
            MainActor.assumeIsolated { self?.yield(.activity(Self.activity(from: state))) }
        }.store(in: &subscriptions)
        client.$chatHistory.sink { [weak self] items in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.history = Self.historyEntries(from: items)
                self.emitTranscript()
            }
        }.store(in: &subscriptions)
        client.$mcpToolCalls.sink { [weak self] calls in
            MainActor.assumeIsolated { self?.apply(calls) }
        }.store(in: &subscriptions)
    }

    /// Glue over the SDK's `Message`, whose initializer is internal, so it is not unit-tested.
    /// Typed user messages (no event ID) are already in the session's transcript as local
    /// items, and a tentative user transcript gets a new ID on every update, so both are skipped.
    private static func historyEntries(from items: [any ChatHistoryItem]) -> [AgentHistoryEntry] {
        items.compactMap { item in
            if let message = item.message {
                switch message.role {
                case .user:
                    guard message.isFinal, message.eventId != nil else { return nil }
                    return AgentHistoryEntry(id: message.id, kind: .user(message.content))
                case .agent:
                    return AgentHistoryEntry(id: message.id, kind: .agent(message.content, isFinal: message.isFinal))
                }
            }
            if let call = item.toolCall {
                return AgentHistoryEntry(id: call.id, kind: .tool(callID: call.toolCallId, name: call.toolName))
            }
            return nil
        }
    }

    private func emitTranscript() {
        guard !history.isEmpty else { return }
        yield(.transcript(AgentTranscriptMapper.map(history, toolStatuses: toolStatuses, toolSummaries: toolSummaries)))
    }

    private func setToolStatus(_ callID: String, _ status: AgentToolStatus) {
        toolStatuses[callID] = status
        if let record = toolRecord(callID) { yield(.transcript([.tool(record)])) }
    }

    /// A record for a call the session already shows: one in the history, or an MCP call.
    private func toolRecord(_ callID: String) -> AgentToolRecord? {
        let name: String? = history.lazy.compactMap { entry -> String? in
            if case .tool(callID, let name) = entry.kind { return name }
            return nil
        }.first ?? client?.mcpToolCalls.first(where: { $0.toolCallId == callID })?.toolName
        guard let name else { return nil }
        return AgentToolRecord(
            id: callID,
            name: name,
            summary: toolSummaries[callID] ?? "",
            status: toolStatuses[callID] ?? .running)
    }

    /// A response for a tool that never reached the client handler (a server or system tool).
    private func recordToolResponse(callID: String, isError: Bool) {
        guard toolStatuses[callID] == nil else { return }
        toolStatuses[callID] = isError ? .failed("The tool failed.") : .done
        emitTranscript()
    }

    private func apply(_ calls: [MCPToolCallEvent]) {
        var updates: [AgentTranscriptItem] = []
        for call in calls {
            let id = call.toolCallId
            toolSummaries[id] = AgentToolSummary.format(name: call.toolName, arguments: call.parametersData)
            let current = toolStatuses[id]
            switch call.state {
            case .awaitingApproval:
                guard !announcedApprovals.contains(id) else { continue }
                announcedApprovals.insert(id)
                toolStatuses[id] = .awaitingApproval
                yield(.mcpApprovalRequested(AgentToolRecord(
                    id: id,
                    name: call.toolName,
                    summary: toolSummaries[id] ?? "",
                    status: .awaitingApproval)))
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
                name: call.toolName,
                summary: toolSummaries[id] ?? "",
                status: toolStatuses[id] ?? .running)))
        }
        if !updates.isEmpty { yield(.transcript(updates)) }
    }
}

/// Feeds the agent's output audio into an `AgentAudioLevelMeter`.
///
/// `didReceive` runs on the SDK's audio thread, so the meter sits behind a `Mutex` and
/// levels are handed to `onLevel` at most about 30 times per second.
final class AgentAudioLevelObserver: ConversationAudioObserver {
    private struct State {
        var meter = AgentAudioLevelMeter()
        var lastEmit: UInt64 = 0
    }

    private static let minimumInterval: UInt64 = 1_000_000_000 / 30

    private let state = Mutex(State())
    private let onLevel: @Sendable (Float) -> Void

    init(onLevel: @escaping @Sendable (Float) -> Void) {
        self.onLevel = onLevel
    }

    func didReceive(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let level: Float? = state.withLock { state in
            let value: Float
            if let channel = buffer.floatChannelData?[0] {
                value = state.meter.ingest(UnsafeBufferPointer(start: channel, count: frames))
            } else if let channel = buffer.int16ChannelData?[0] {
                let samples = (0..<frames).map { Float(channel[$0]) / Float(Int16.max) }
                value = samples.withUnsafeBufferPointer { state.meter.ingest($0) }
            } else {
                return nil
            }
            guard now &- state.lastEmit >= Self.minimumInterval else { return nil }
            state.lastEmit = now
            return value
        }
        if let level { onLevel(level) }
    }
}
