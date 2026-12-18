import Foundation

/// Owns one agent conversation at a time and exposes its state to the UI.
///
/// Transport seam: the session installs a wrapper as `transport.toolHandler` on every launch. When the transport
/// delivers a tool call, the wrapper adds a running `AgentToolRecord`, runs `toolHandler`, updates the record from the
/// reply, and RETURNS the reply to the transport, which delivers it. `sendToolResult` is used only by
/// `resolvePendingTool` to answer a call that earlier returned `.pending`. Calls from a transport that is no longer
/// current are ignored.
///
/// MCP calls the agent's host server holds for approval come as `.mcpApprovalRequested`. The session adds an
/// awaiting record under `AgentMCP.recordID` of the call id, hands `mcpApprovalHandler` the request for it, and
/// answers it through `answerMCPApproval`; `resolvePendingTool` never answers one. Going to the background ends
/// a conversation, voice or text (`VoiceMuxRootModel`), which cancels an approval still waiting.
@MainActor final class AgentSession: ObservableObject {
    @Published private(set) var phase: AgentPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            updateScreenAwake()
            VoiceMuxLog.info(.agent, "phase", [
                "phase": phase.logName, "mode": mode.map { "\($0)" } ?? "none", "conversation": conversation
            ])
            switch phase {
            case .ended, .failed:
                // A launch that fails, or a conversation that ends, before the composer took the keyboard
                // drops the request, so a later drawer doesn't take it unasked.
                composerFocusRequested = false
                // A message waiting for the conversation goes back into the draft, to send once one is live.
                if let pending = pendingSend {
                    pendingSend = nil
                    keepUnsent(pending)
                    let isMissingAgent = phase == .failed(message: AgentConfigurationError.missingAgent.localizedDescription)
                    for id in pendingHistoryIDs { composerHistory?.setOutcome(isMissingAgent ? .rejected : .failed, for: id) }
                    pendingHistoryIDs = []
                }
                failRunningHostCalls { setStatus($0, .failed(Self.endedMessage)) }
                history?.record(transcript, noted: &historyRecording)
                hideAfterEnding()
            case .live:
                if pendingSend != nil { Task { await sendPending() } }
            case .idle, .connecting: break
            }
        }
    }
    @Published private(set) var activity: AgentActivity = .listening
    /// Notices a typed message the agent never answers (`AgentReplyWatchdog`); made at the first launch.
    lazy var replyWatchdog = AgentReplyWatchdog(session: self)
    @Published private(set) var transcript: [AgentTranscriptItem] = []
    /// The audio level lives apart from the rest of the state, so a meter tick (up to 30 a second) redraws
    /// only the orbs that show it, not every view observing the session.
    let meter = AgentAudioLevel()
    var audioLevel: Float { meter.level }
    @Published private(set) var isMicMuted = false
    /// The agent's speech is stopped and kept quiet (`setAgentSpeechPaused`), as when the headphones went.
    @Published private(set) var isAgentSpeechPaused = false
    /// What the drawer's composer holds and hasn't sent. It lives here rather than in the composer, whose view goes
    /// with the drawer's sheet each time the drawer docks. Emptied on send and when a new conversation starts, except
    /// one that carries on a text conversation by voice; a draft left when a conversation stops stays until then.
    @Published var composerDraft = ""
    /// Asks the drawer's composer to take the keyboard as soon as it can (it is up and the conversation live),
    /// as the Ask bar on Home does; the composer clears it once it has. It is dropped when the drawer goes
    /// down, or the conversation fails or ends, before then.
    @Published var composerFocusRequested = false
    /// A message sent before the conversation was live (`sendStartingConversation`).
    private var pendingSend: String?
    /// The history entries of the messages in `pendingSend`.
    private var pendingHistoryIDs: [UUID] = []
    /// Where the drawer's messages are kept before their send (`ComposerHistoryStore`); nil keeps none.
    private let composerHistory: (any ComposerHistoryRecording)?
    /// The memory of earlier conversations; nil keeps and tells none.
    private let history: AgentHistoryKeeper?
    private var historyRecording = AgentHistoryRecording()
    /// How the agent is on screen. A new conversation always starts docked. An ended or failed one hides
    /// after `endedLineDuration`, but only from the dock: the timer never closes `.expanded` or `.voice`, and
    /// coming back to the dock after the end starts the timer again.
    @Published var presentation: AgentPresentation = .hidden {
        didSet {
            guard presentation != oldValue else { return }
            if oldValue == .expanded { composerFocusRequested = false }
            guard presentation == .docked else { return }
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
    /// Takes the approval request for each MCP call the host server holds, stamped with its conversation.
    /// `AgentApprovalCoordinator` sets it to queue the request in its `AgentApprovalCenter`.
    var mcpApprovalHandler: (@MainActor (AgentApprovalRequest) -> Void)?
    /// The host MCP server's name for approval cards (`AgentConfiguration.hostServerName`), read as each MCP
    /// call arrives; nil or unset when none is configured.
    var hostServerName: (@MainActor () -> String?)?

    private let transportFactory: @MainActor () throws -> any AgentTransport
    private let contextProvider: @MainActor () -> [String: String]
    private var transport: (any AgentTransport)?
    /// The mode of the conversation that is connecting or live; nil once it ends.
    private(set) var mode: AgentMode? {
        didSet { updateScreenAwake() }
    }

    /// The voice conversation keeps the screen on while it connects or is live, so the lock doesn't stop it.
    var screenAwake: ScreenAwakeController = .shared

    private func updateScreenAwake() {
        let inVoice = mode == .voice && (phase == .connecting || phase == .live)
        screenAwake.set(.voiceSession, inVoice)
    }
    /// Identifies the current conversation. Bumped by each `launch` that starts one and by `end`, so
    /// work begun for one conversation can tell it is stale.
    private(set) var conversation = 0
    private var eventsTask: Task<Void, Never>?
    private var localCounter = 0
    /// Waits out how long an ended or failed conversation stays on screen. Tests inject their own clock.
    private let sleep: @MainActor (Duration) async -> Void
    /// Waits out `connectTimeout`; separate from `sleep` so tests can time out a connection on their own.
    private let connectTimeoutSleep: @MainActor (Duration) async -> Void
    private var hideTask: Task<Void, Never>?
    /// The conversation `endForBackground` ended, until the app is back (`showEndLineAfterBackground`).
    var endedForBackground: Int?
    /// Keeps an ended conversation's dock up past its end line while true: standby (`AgentCheckInScheduler`).
    var holdsDockAfterEnding: (@MainActor () -> Bool)?
    /// The check-in tools (`AgentCheckIn`), answered by `AgentCheckInScheduler`; the root model sets them.
    var checkInTools: [String: @MainActor (AgentToolCall) -> AgentToolReply] = [:]
    private var connectWatchdog: Task<Void, Never>?
    /// What the new conversation is told of the text one it carries on, once it is live; nil when nothing.
    private var carriedContext: String?
    /// Telling the live conversation the style, then what it carries on; every other update waits for it.
    private var opening: (conversation: Int, task: Task<Void, Never>)?
    /// The record ids of this conversation's MCP calls.
    private(set) var mcpRecordIDs: Set<String> = []
    /// The conversation whose calls' records the transcript holds under the calls' own ids: the current one, or
    /// the last one while its end line shows.
    private var transcriptConversation = 0
    /// Where the records of calls from conversations a voice one carried on went, by conversation and call id:
    /// carried over, a record takes an id of its own, and a call still running answers under the old one.
    private var carriedToolIDs: [Int: [String: String]] = [:]

    init(
        transportFactory: @escaping @MainActor () throws -> any AgentTransport,
        contextProvider: @escaping @MainActor () -> [String: String],
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        connectTimeoutSleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        composerHistory: (any ComposerHistoryRecording)? = nil,
        history: AgentHistoryKeeper? = nil
    ) {
        self.composerHistory = composerHistory
        self.history = history
        self.transportFactory = transportFactory
        self.contextProvider = contextProvider
        self.sleep = sleep
        self.connectTimeoutSleep = connectTimeoutSleep
    }

    func toolRecord(_ id: String) -> AgentToolRecord? {
        for case .tool(let record) in transcript where record.id == id { return record }
        return nil
    }

    /// Starts a conversation in `mode`, docked or in `presentation` when one is given. If one in that mode is
    /// already connecting or live, it keeps going and moves to `presentation`; without one, it keeps its
    /// presentation, except that a hidden one comes back to the dock.
    ///
    /// Voice from a text conversation that is connecting or live still starts a new conversation (audio
    /// can't be added to a text one), but carries the text one on: its transcript and the composer draft
    /// stay, under a "Switched to voice" divider, and the new conversation is told its latest messages as a
    /// contextual update once it is live. `carryingOn` carries on one that just ended the same way, under its own
    /// divider and introduction: a check-in reopening a quiet one (`AgentCheckInScheduler`).
    func launch(
        mode: AgentMode, presentation requested: AgentPresentation? = nil, carryingOn carried: AgentCarryOn? = nil
    ) async {
        if phase == .connecting || phase == .live, self.mode == mode {
            if let requested {
                presentation = requested
            } else if presentation == .hidden {
                presentation = .docked
            }
            return
        }
        let switches = mode == .voice && self.mode == .text && (phase == .connecting || phase == .live)
        let carryOn = carried ?? (switches ? .switchedToVoice : nil)
        let carriesOn = carryOn != nil
        // The phase line that follows can't name the mode yet: it is set just after.
        VoiceMuxLog.info(.agent, "launch", ["mode": "\(mode)", "carries_on": carriesOn])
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
        if let carryOn {
            carryOverTranscript(carryOn)
        } else {
            startFreshTranscript()
        }
        transcriptConversation = conversation
        mcpRecordIDs = []
        _ = replyWatchdog
        activity = .listening
        meter.reset()
        isMicMuted = false
        isAgentSpeechPaused = false

        guard let transport = makeTransport(mode: mode, conversation: launchConversation) else { return }
        // Whatever bumps `conversation` from here on also tears this transport down.
        do {
            try await transport.start(mode: mode, dynamicVariables: contextProvider())
        } catch {
            VoiceMuxLog.error(.agent, "start.failed", ["mode": "\(mode)"], error: error)
            if conversation == launchConversation { phase = .failed(message: error.localizedDescription) }
        }
    }

    /// The launch's transport, wired to the session, with a watchdog failing a connection that never comes up.
    private func makeTransport(mode: AgentMode, conversation launchConversation: Int) -> (any AgentTransport)? {
        let transport: any AgentTransport
        do {
            transport = try transportFactory()
        } catch {
            VoiceMuxLog.error(.agent, "transport.makeFailed", ["mode": "\(mode)"], error: error)
            phase = .failed(message: error.localizedDescription)
            return nil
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
        // A connection that never comes up (no audio route in voice, a stalled network) fails rather than
        // leaving the user on "connecting" forever.
        connectWatchdog?.cancel()
        connectWatchdog = Task { [weak self] in
            await self?.connectTimeoutSleep(Self.connectTimeout)
            guard !Task.isCancelled, let self, self.conversation == launchConversation, self.phase == .connecting else { return }
            let message = mode == .voice ? Self.voiceConnectTimeoutMessage : Self.textConnectTimeoutMessage
            VoiceMuxLog.error(.agent, "connect.timedOut", ["mode": "\(mode)", "limit_s": Self.connectTimeout.components.seconds])
            await self.close(as: .failed(message: message))
        }
        return transport
    }

    /// Sends a message the user wrote. One that can't go, the conversation not live or the send failing, goes back
    /// into the draft, ahead of anything written since, and the conversation's phase says why.
    /// Sends a message written in the drawer, starting a text conversation for it when none is connecting or
    /// live; the drawer stays up. A message sent before the conversation is live waits for it, and goes back into
    /// the draft if the conversation fails or ends first, as when no agent is set up.
    func sendStartingConversation(_ text: String, dictated: Bool = false) async {
        // Kept before anything is tried, so a send that fails or never finishes doesn't lose it.
        let historyID = composerHistory?.recordBeforeSend(text, target: .agent, dictated: dictated)
        if phase == .live, transport != nil, pendingSend == nil {
            await deliver(text, historyIDs: historyID.map { [$0] } ?? [])
            return
        }
        // Joins a message still waiting, so the two go in the order they were written.
        pendingSend = pendingSend.map { $0 + "\n" + text } ?? text
        if let historyID { pendingHistoryIDs.append(historyID) }
        guard phase != .connecting, phase != .live else { return }
        VoiceMuxLog.info(.agent, "send.startsConversation")
        await launch(mode: .text, presentation: presentation == .voice ? .voice : .expanded)
    }

    /// Sends the message that waited for the conversation, now live.
    private func sendPending() async {
        guard phase == .live, let pending = pendingSend else { return }
        pendingSend = nil
        let ids = pendingHistoryIDs
        pendingHistoryIDs = []
        await deliver(pending, historyIDs: ids)
    }

    func send(_ text: String) async {
        await deliver(text, historyIDs: [])
    }

    /// Sends `text`, then gives the history entries it was kept under its outcome.
    private func deliver(_ text: String, historyIDs: [UUID]) async {
        guard let transport, phase == .live else {
            keepUnsent(text)
            for id in historyIDs { composerHistory?.setOutcome(.failed, for: id) }
            return
        }
        localCounter += 1
        let id = "local-user-\(localCounter)"
        upsert(.user(id: id, text: text))
        let sent = conversation
        do {
            try await transport.send(text: text)
            for historyID in historyIDs { composerHistory?.setOutcome(.sent, for: historyID) }
        } catch {
            VoiceMuxLog.error(.agent, "send.failed", error: error)
            for historyID in historyIDs { composerHistory?.setOutcome(.failed, for: historyID) }
            transcript.removeAll { $0.id == id }
            keepUnsent(text)
            // One sent before a newer launch, as a switch to voice, leaves that conversation alone.
            if conversation == sent { await close(as: .failed(message: error.localizedDescription)) }
        }
    }

    private func keepUnsent(_ text: String) {
        composerDraft = composerDraft.isEmpty ? text : text + " " + composerDraft
    }

    /// Ends the conversation, including one still connecting whose launch waits on the previous
    /// transport's end; that launch then gives up.
    func end(reason: String? = nil) async {
        guard transport != nil || phase == .connecting else { return }
        await close(as: .ended(reason: reason))
    }

    /// Closes the conversation, ended or failed: its approvals fail and its transport ends.
    private func close(as closed: AgentPhase) async {
        conversation += 1
        failAwaitingApprovals()
        carriedContext = nil
        phase = closed
        mode = nil
        await teardownTransport()
    }

    func toggleMic() async {
        await setMicMuted(!isMicMuted)
    }

    /// Stops the agent's speech and keeps it quiet, or lets it speak again; nothing without a conversation.
    /// `isAgentSpeechPaused` changes only once the transport has taken it.
    func setAgentSpeechPaused(_ paused: Bool) async {
        guard let transport else { return }
        do {
            try await transport.pauseAgentSpeech(paused)
            isAgentSpeechPaused = paused
        } catch {}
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
        if let opening, opening.conversation == conversation { await opening.task.value }
        guard let transport, phase == .live else { return }
        try? await transport.updateContext(text)
    }

    /// Answers a client tool call that returned `.pending`. An MCP call's record is never answered here.
    func resolvePendingTool(callID: String, reply: AgentToolReply) async {
        guard !mcpRecordIDs.contains(callID) else { return }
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

    /// Tells the agent whether the user approved the MCP call `callID` (the agent's call id) and marks its record
    /// running or denied. Does nothing unless that call's record awaits approval; with no conversation left
    /// the record is failed instead.
    func answerMCPApproval(callID: String, approved: Bool) async {
        let id = AgentMCP.recordID(callID)
        guard mcpRecordIDs.contains(id), toolRecord(id)?.status == .awaitingApproval else { return }
        guard let transport else {
            setStatus(id, .failed(Self.endedMessage))
            return
        }
        setStatus(id, approved ? .running : .denied)
        do {
            try await transport.answerMCPApproval(callID: callID, approved: approved)
        } catch {
            setStatus(id, .failed("Couldn't send the answer to the agent."))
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
            await sleep(Self.endedLineDuration())
            guard let self, !Task.isCancelled, self.conversation == endedConversation,
                  self.presentation == .docked, self.holdsDockAfterEnding?() != true else { return }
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

    /// Keeps the transcript of the text conversation a voice one carries on, under a divider, and what the
    /// voice one is to be told of it. A call still awaiting approval can no longer be answered. The kept
    /// items take ids of their own, so the new conversation's items never replace them.
    private func carryOverTranscript(_ carryOn: AgentCarryOn) {
        failAwaitingApprovals()
        // A text conversation switched to voice never ends, but its host calls are no longer heard from.
        failRunningHostCalls { setStatus($0, .failed(Self.endedMessage)) }
        let messages = transcript.compactMap { item -> String? in
            switch item {
            case .user(_, let text): return Self.contextLine("User", text)
            case .agent(_, let text, _): return Self.contextLine("Agent", text)
            case .tool, .divider: return nil
            }
        }.suffix(Self.carriedMessageLimit)
        carriedContext = messages.isEmpty ? nil : (
            [carryOn.introduction + " The conversation so far, oldest first:"] + messages
        ).joined(separator: "\n")
        guard !transcript.isEmpty else { return }
        let prefix = "earlier-\(conversation)-"
        historyRecording.carried(prefix: prefix)
        carriedToolIDs = carriedToolIDs.mapValues { ids in ids.mapValues { prefix + $0 } }
        var carried: [String: String] = [:]
        for case .tool(let record) in transcript { carried[record.id] = prefix + record.id }
        carriedToolIDs[transcriptConversation] = carried
        transcript = transcript.map { item in
            switch item {
            case .user(let id, let text): return .user(id: prefix + id, text: text)
            case .agent(let id, let text, let isFinal): return .agent(id: prefix + id, text: text, isFinal: isFinal)
            case .divider(let id, let text): return .divider(id: prefix + id, text: text)
            case .tool(let record):
                return .tool(AgentToolRecord(
                    id: prefix + record.id, name: record.name, summary: record.summary, status: record.status))
            }
        } + [.divider(id: "divider-\(conversation)", text: carryOn.divider)]
    }

    private func teardownTransport() async {
        eventsTask?.cancel()
        eventsTask = nil
        let old = transport
        transport = nil
        await old?.end()
    }

    /// Where the record of call `id`, made in conversation `started`, is now: under its own id while the
    /// transcript is that conversation's, under the id it took if a voice conversation carried it on, and
    /// nowhere once the transcript was cleared for another conversation.
    private func recordID(ofCall id: String, from started: Int) -> String? {
        if started == transcriptConversation { return id }
        return carriedToolIDs[started]?[id]
    }

    private func setStatus(_ id: String, _ status: AgentToolStatus) {
        guard let index = transcript.firstIndex(where: { $0.id == id }),
              case .tool(var record) = transcript[index] else { return }
        record.status = status
        transcript[index] = .tool(record)
    }

    private func upsert(_ item: AgentTranscriptItem) {
        historyRecording.arrived(item.id)
        if let index = transcript.firstIndex(where: { $0.id == item.id }) {
            transcript[index] = item
        } else {
            transcript.append(item)
        }
    }

    private func apply(_ event: AgentTransportEvent) {
        switch event {
        case .phase(let phase):
            self.phase = phase
            if phase == .live { sendOpeningContext() }
        case .activity(let activity): self.activity = activity
        case .transcript(let items): items.forEach(upsert)
        case .audioLevel(let level): meter.record(agent: level)
        case .micLevel(let level): meter.record(mic: isMicMuted ? 0 : level)
        case .mcpApprovalRequested(let approval):
            let request = AgentApprovalRequest.hostServer(
                approval, conversation: conversation, serverName: hostServerName?().flatMap(AgentConfiguration.hostServerName))
            mcpRecordIDs.insert(request.id)
            historyRecording.called(request.id, arguments: approval.call.arguments)
            upsert(.tool(AgentToolRecord(
                id: request.id,
                name: approval.call.name,
                summary: AgentToolSummary.format(name: approval.call.name, arguments: approval.call.arguments),
                status: .awaitingApproval)))
            mcpApprovalHandler?(request)
        }
    }
}

extension AgentSession {
    /// Runs a call from the agent: `recall_history` from the session's history when it keeps one, every other
    /// through `toolHandler`.
    fileprivate func handleToolCall(_ call: AgentToolCall, from source: any AgentTransport) async -> AgentToolReply {
        guard transport === source else {
            return .failure(message: Self.endedMessage, userRejected: false)
        }
        historyRecording.called(call.id, arguments: call.arguments)
        upsert(.tool(AgentToolRecord(
            id: call.id,
            name: call.name,
            summary: AgentToolSummary.format(name: call.name, arguments: call.arguments),
            status: .running)))
        let started = conversation
        let reply: AgentToolReply
        if let answer = sessionTools[call.name] {
            reply = answer(call)
        } else {
            reply = await toolHandler?(call) ?? .failure(message: "Tools are unavailable.", userRejected: false)
        }
        if let id = recordID(ofCall: call.id, from: started) { setStatus(id, reply.toolStatus) }
        return reply
    }

    /// The tools the session answers itself, by name: they act on the conversation, not the terminal.
    private var sessionTools: [String: @MainActor (AgentToolCall) -> AgentToolReply] {
        var tools: [String: @MainActor (AgentToolCall) -> AgentToolReply] = [
            AgentViewTools.setViewName: { [unowned self] in setAgentView($0) },
            AgentViewTools.endName: { [unowned self] _ in endAfterGoodbye() }
        ]
        if let history { tools[AgentHistoryRecall.name] = { history.recall($0.arguments) } }
        tools.merge(checkInTools) { $1 }
        return tools
    }

    /// A new conversation's transcript, empty, noted for history where the screen is now.
    fileprivate func startFreshTranscript() {
        transcript = []
        carriedToolIDs = [:]
        composerDraft = ""
        carriedContext = nil
        historyRecording.begin(context: contextProvider())
    }

    /// Tells a conversation that just went live how to talk (`AgentStyleInstruction`), then what it remembers
    /// of earlier ones, then of the text conversation it carries on, before any other update.
    fileprivate func sendOpeningContext() {
        let carried = carriedContext
        carriedContext = nil
        let liveConversation = conversation
        opening = (liveConversation, Task { [weak self] in
            guard let self, self.conversation == liveConversation, let transport = self.transport else { return }
            do {
                try await transport.updateContext(AgentStyleInstruction.text)
                VoiceMuxLog.info(.agent, "context.styleSent")
            } catch {
                VoiceMuxLog.error(.agent, "context.styleFailed", error: error)
            }
            if self.conversation == liveConversation { await self.history?.tell(transport) }
            guard let carried, self.conversation == liveConversation, self.phase == .live else { return }
            try? await transport.updateContext(carried)
        })
    }
}
