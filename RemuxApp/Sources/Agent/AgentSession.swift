import Foundation

/// Owns one agent conversation at a time and exposes its state to the UI.
///
/// Transport seam: the session installs a wrapper as `transport.toolHandler` on every
/// launch. When the transport delivers a tool call, the wrapper adds a running
/// `AgentToolRecord`, runs `toolHandler`, updates the record from the reply, and RETURNS
/// the reply to the transport, which delivers it. `sendToolResult` is used only by
/// `resolvePendingTool` to answer a call that earlier returned `.pending`. Calls from a
/// transport that is no longer current are ignored.
@MainActor final class AgentSession: ObservableObject {
    @Published private(set) var phase: AgentPhase = .idle
    @Published private(set) var activity: AgentActivity = .listening
    @Published private(set) var transcript: [AgentTranscriptItem] = []
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var isMicMuted = false
    @Published var presentation: AgentPresentation = .hidden

    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)?

    private let transportFactory: @MainActor () throws -> any AgentTransport
    private let contextProvider: @MainActor () -> [String: String]
    private var transport: (any AgentTransport)?
    private var mode: AgentMode?
    private var eventsTask: Task<Void, Never>?
    private var localCounter = 0

    init(
        transportFactory: @escaping @MainActor () throws -> any AgentTransport,
        contextProvider: @escaping @MainActor () -> [String: String]
    ) {
        self.transportFactory = transportFactory
        self.contextProvider = contextProvider
    }

    func toolRecord(_ id: String) -> AgentToolRecord? {
        for case .tool(let record) in transcript where record.id == id { return record }
        return nil
    }

    func launch(mode: AgentMode) async {
        if phase == .connecting || phase == .live {
            if self.mode == mode {
                if presentation == .hidden { presentation = .docked }
                return
            }
            await end()
        }
        phase = .connecting
        self.mode = mode
        if presentation == .hidden { presentation = .docked }
        await teardownTransport()
        transcript = []
        activity = .listening
        audioLevel = 0
        isMicMuted = false

        let transport: any AgentTransport
        do {
            transport = try transportFactory()
        } catch {
            phase = .failed(message: error.localizedDescription)
            return
        }
        self.transport = transport
        transport.toolHandler = { [weak self, weak transport] call in
            guard let self, let transport else {
                return .failure(message: "The agent is not available.", userRejected: false)
            }
            return await self.handleToolCall(call, from: transport)
        }
        let stream = transport.events
        eventsTask = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                self?.apply(event)
            }
        }
        do {
            try await transport.start(mode: mode, dynamicVariables: contextProvider())
        } catch {
            if self.transport === transport { phase = .failed(message: error.localizedDescription) }
        }
    }

    func send(_ text: String) async {
        guard let transport, phase == .live else { return }
        localCounter += 1
        upsert(.user(id: "local-user-\(localCounter)", text: text))
        do { try await transport.send(text: text) } catch { phase = .failed(message: error.localizedDescription) }
    }

    func end() async {
        guard transport != nil else { return }
        await teardownTransport()
        phase = .ended(reason: nil)
        mode = nil
    }

    func toggleMic() async {
        guard let transport else { return }
        let muted = !isMicMuted
        do {
            try await transport.setMicMuted(muted)
            isMicMuted = muted
        } catch {}
    }

    func pushContext(_ text: String) async {
        guard let transport, phase == .live else { return }
        try? await transport.updateContext(text)
    }

    func resolvePendingTool(callID: String, reply: AgentToolReply) async {
        guard let record = toolRecord(callID), record.status == .awaitingApproval else { return }
        setStatus(callID, Self.status(for: reply))
        do {
            try await transport?.sendToolResult(callID: callID, reply: reply)
        } catch {
            setStatus(callID, .failed("Couldn't send the result to the agent."))
        }
    }

    // MARK: - Private

    private func teardownTransport() async {
        eventsTask?.cancel()
        eventsTask = nil
        let old = transport
        transport = nil
        await old?.end()
    }

    private func handleToolCall(_ call: AgentToolCall, from source: any AgentTransport) async -> AgentToolReply {
        guard transport === source else {
            return .failure(message: "The conversation has ended.", userRejected: false)
        }
        upsert(.tool(AgentToolRecord(
            id: call.id,
            name: call.name,
            summary: AgentToolSummary.format(name: call.name, arguments: call.arguments),
            status: .running)))
        let reply = await toolHandler?(call) ?? .failure(message: "Tools are unavailable.", userRejected: false)
        setStatus(call.id, Self.status(for: reply))
        return reply
    }

    private static func status(for reply: AgentToolReply) -> AgentToolStatus {
        switch reply {
        case .result: return .done
        case .pending: return .awaitingApproval
        case .failure(_, userRejected: true): return .denied
        case .failure(let message, userRejected: false): return .failed(message)
        }
    }

    private func setStatus(_ id: String, _ status: AgentToolStatus) {
        guard let index = transcript.firstIndex(where: { $0.id == id }),
              case .tool(var record) = transcript[index] else { return }
        record.status = status
        transcript[index] = .tool(record)
    }

    private func upsert(_ item: AgentTranscriptItem) {
        if let index = transcript.firstIndex(where: { $0.id == item.id }) {
            transcript[index] = item
        } else {
            transcript.append(item)
        }
    }

    private func apply(_ event: AgentTransportEvent) {
        switch event {
        case .phase(let phase): self.phase = phase
        case .activity(let activity): self.activity = activity
        case .transcript(let items): items.forEach(upsert)
        case .audioLevel(let level): audioLevel = level
        case .mcpApprovalRequested(var record):
            record.status = .awaitingApproval
            upsert(.tool(record))
        }
    }
}
