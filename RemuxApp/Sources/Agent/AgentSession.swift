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
    @Published private(set) var phase: AgentPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            switch phase {
            case .ended, .failed: hideAfterEnding()
            case .idle, .connecting, .live: break
            }
        }
    }
    @Published private(set) var activity: AgentActivity = .listening
    @Published private(set) var transcript: [AgentTranscriptItem] = []
    /// The audio level lives apart from the rest of the state, so a meter tick (up to 30 a second) redraws
    /// only the orbs that show it, not every view observing the session.
    let meter = AgentAudioLevel()
    var audioLevel: Float { meter.level }
    @Published private(set) var isMicMuted = false
    /// What the drawer's composer holds and hasn't sent. It lives here rather than in the composer, whose
    /// view goes with the drawer's sheet each time the drawer docks. Emptied on send and when a new
    /// conversation starts; a draft left when a conversation stops stays until then.
    @Published var composerDraft = ""
    /// How the agent is on screen. A new conversation always starts docked. An ended or failed one hides
    /// after `endedLineDuration`, but only from the dock: the timer never closes `.expanded` or `.voice`, and
    /// coming back to the dock after the end starts the timer again.
    @Published var presentation: AgentPresentation = .hidden {
        didSet {
            guard presentation != oldValue, presentation == .docked else { return }
            switch phase {
            case .ended, .failed: hideAfterEnding()
            case .idle, .connecting, .live: break
            }
        }
    }

    /// The transcript item the drawer should open at, set by tapping the dock's "Tap to review". The transcript
    /// scrolls to it once the drawer is up and clears it.
    @Published var reviewTargetID: String?

    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)?

    private let transportFactory: @MainActor () throws -> any AgentTransport
    private let contextProvider: @MainActor () -> [String: String]
    private var transport: (any AgentTransport)?
    /// The mode of the conversation that is connecting or live; nil once it ends.
    private(set) var mode: AgentMode?
    /// Identifies the current conversation. Bumped by each `launch` that starts one and by `end`, so
    /// work begun for one conversation can tell it is stale.
    private(set) var conversation = 0
    private var eventsTask: Task<Void, Never>?
    private var localCounter = 0
    /// Waits out how long an ended or failed conversation stays on screen. Tests inject their own clock.
    private let sleep: @MainActor (Duration) async -> Void
    private var hideTask: Task<Void, Never>?

    /// How long the dock shows the end or error line before it goes.
    static let endedLineDuration: Duration = .seconds(4)

    init(
        transportFactory: @escaping @MainActor () throws -> any AgentTransport,
        contextProvider: @escaping @MainActor () -> [String: String],
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.transportFactory = transportFactory
        self.contextProvider = contextProvider
        self.sleep = sleep
    }

    func toolRecord(_ id: String) -> AgentToolRecord? {
        for case .tool(let record) in transcript where record.id == id { return record }
        return nil
    }

    /// Starts a conversation in `mode`, docked or in `presentation` when one is given. If one in that mode is
    /// already connecting or live, it keeps going and moves to `presentation`; without one, it keeps its
    /// presentation, except that a hidden one comes back to the dock.
    func launch(mode: AgentMode, presentation requested: AgentPresentation? = nil) async {
        if phase == .connecting || phase == .live, self.mode == mode {
            if let requested {
                presentation = requested
            } else if presentation == .hidden {
                presentation = .docked
            }
            return
        }
        // A newer launch or an end while this one waits on the old transport's end wins.
        conversation += 1
        let launchConversation = conversation
        hideTask?.cancel()
        hideTask = nil
        phase = .connecting
        self.mode = mode
        presentation = requested ?? .docked
        await teardownTransport()
        guard conversation == launchConversation else { return }
        transcript = []
        composerDraft = ""
        activity = .listening
        meter.level = 0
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
        // Whatever bumps `conversation` from here on also tears this transport down.
        do {
            try await transport.start(mode: mode, dynamicVariables: contextProvider())
        } catch {
            if conversation == launchConversation { phase = .failed(message: error.localizedDescription) }
        }
    }

    func send(_ text: String) async {
        guard let transport, phase == .live else { return }
        localCounter += 1
        upsert(.user(id: "local-user-\(localCounter)", text: text))
        do { try await transport.send(text: text) } catch { phase = .failed(message: error.localizedDescription) }
    }

    /// Ends the conversation, including one still connecting whose launch waits on the previous
    /// transport's end; that launch then gives up.
    func end(reason: String? = nil) async {
        guard transport != nil || phase == .connecting else { return }
        conversation += 1
        failAwaitingApprovals()
        phase = .ended(reason: reason)
        mode = nil
        await teardownTransport()
    }

    func toggleMic() async {
        await setMicMuted(!isMicMuted)
    }

    /// Mutes or unmutes the microphone of the current conversation; nothing without one. `isMicMuted`
    /// changes only once the transport has taken it.
    func setMicMuted(_ muted: Bool) async {
        guard let transport else { return }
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
        guard let transport else {
            setStatus(callID, .failed(Self.endedMessage))
            return
        }
        setStatus(callID, reply.toolStatus)
        do {
            try await transport.sendToolResult(callID: callID, reply: reply)
        } catch {
            setStatus(callID, .failed("Couldn't send the result to the agent."))
        }
    }

    /// Fails a call awaiting approval without telling the agent, for a conversation that can no longer be
    /// answered: one that ended or failed. Does nothing unless the call is awaiting approval.
    func abandonPendingTool(callID: String) {
        guard toolRecord(callID)?.status == .awaitingApproval else { return }
        setStatus(callID, .failed(Self.endedMessage))
    }

    /// Keeps the end or error line on screen for `endedLineDuration`, then hides the dock, unless a new
    /// conversation has started by then or the agent is no longer docked. Called whenever the phase becomes
    /// ended or failed, and whenever the agent returns to the dock after that.
    func hideAfterEnding() {
        hideTask?.cancel()
        let endedConversation = conversation
        hideTask = Task { [weak self, sleep] in
            await sleep(Self.endedLineDuration)
            guard let self, !Task.isCancelled, self.conversation == endedConversation,
                  self.presentation == .docked else { return }
            switch self.phase {
            case .ended, .failed: self.presentation = .hidden
            case .idle, .connecting, .live: break
            }
        }
    }

    // MARK: - Private

    private static let endedMessage = "The conversation has ended."

    /// A call awaiting the user's approval can no longer be answered once the conversation ends.
    private func failAwaitingApprovals() {
        for case .tool(let record) in transcript where record.status == .awaitingApproval {
            abandonPendingTool(callID: record.id)
        }
    }

    private func teardownTransport() async {
        eventsTask?.cancel()
        eventsTask = nil
        let old = transport
        transport = nil
        await old?.end()
    }

    private func handleToolCall(_ call: AgentToolCall, from source: any AgentTransport) async -> AgentToolReply {
        guard transport === source else {
            return .failure(message: Self.endedMessage, userRejected: false)
        }
        upsert(.tool(AgentToolRecord(
            id: call.id,
            name: call.name,
            summary: AgentToolSummary.format(name: call.name, arguments: call.arguments),
            status: .running)))
        let reply = await toolHandler?(call) ?? .failure(message: "Tools are unavailable.", userRejected: false)
        setStatus(call.id, reply.toolStatus)
        return reply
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
        case .audioLevel(let level): meter.level = level
        case .mcpApprovalRequested(var record):
            record.status = .awaitingApproval
            upsert(.tool(record))
        }
    }
}

/// The agent's audio level, observed on its own by the views that draw it.
@MainActor final class AgentAudioLevel: ObservableObject {
    @Published fileprivate(set) var level: Float = 0
}
