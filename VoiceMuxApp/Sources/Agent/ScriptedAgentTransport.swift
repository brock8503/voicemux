import AVFAudio
import Foundation

/// Replays an `AgentScript`. Used by unit tests and UI tests.
///
/// Every `start`, `send` and `updateContext` runs the matching script steps in order, then waits until the
/// consumer of `events` has applied every event emitted, so a session's state shows them when the call returns
/// however the tasks are ordered; then it yields to the main actor a few times, for work that applying started.
@MainActor final class ScriptedAgentTransport: AgentTransport {
    private let script: AgentScript
    private var channel: ScriptedEventChannel?
    private var agentItemID: String?
    private var counter = 0
    private var historyReader = AgentHistoryReader()
    /// Shows replies as they are spoken, in a voice conversation of a script that paces them.
    private var reveal: AgentReplyReveal?

    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)?
    private(set) var sentTexts: [String] = []
    private(set) var contextUpdates: [String] = []
    private(set) var toolReplies: [String: AgentToolReply] = [:]
    private(set) var mcpApprovals: [String: Bool] = [:]
    private(set) var micMutedStates: [Bool] = []
    private(set) var agentSpeechPausedStates: [Bool] = []
    private(set) var sentToolResults: [String] = []
    private(set) var startCount = 0
    private(set) var startedDynamicVariables: [String: String]?
    private(set) var endCount = 0

    /// Every transport call in order: `start(<mode>)`, `send(<text>)`, `context:<text>`, `end`,
    /// `mic(<muted>)`, `toolResult(<id>)` and `mcpApproval(<id>,<approved>)`. UI tests read it.
    private(set) var log: [String] = [] {
        didSet { onLogChange?(log) }
    }
    var onLogChange: (@MainActor ([String]) -> Void)?
    /// Sent once, as the user, after `start` has run its script. Set by the UI-test hook.
    var autoSendText: String?

    /// Where an `interruption` emission is posted; the audio coordinator listens on `.default`.
    private let notificationCenter: NotificationCenter

    init(script: AgentScript, notificationCenter: NotificationCenter = .default) {
        self.script = script
        self.notificationCenter = notificationCenter
    }

    /// Taking the stream makes the taker its consumer, whose applying `settle()` waits for.
    var events: AsyncStream<AgentTransportEvent> {
        let channel = currentChannel()
        channel.hasConsumer = true
        return channel.stream
    }

    private func currentChannel() -> ScriptedEventChannel {
        if let channel { return channel }
        let channel = ScriptedEventChannel()
        self.channel = channel
        return channel
    }

    func start(mode: AgentMode, dynamicVariables: [String: String]) async throws {
        await beforeStart?()
        startCount += 1
        let label: String
        switch mode {
        case .voice: label = "voice"
        case .text: label = "text"
        }
        log.append("start(\(label))")
        startedDynamicVariables = dynamicVariables
        _ = currentChannel()
        if mode == .voice, script.paceReplies == true {
            let reveal = AgentReplyReveal()
            reveal.onChange = { [weak self] items in self?.channel?.yield(.transcript(items)) }
            self.reveal = reveal
        }
        await run(.start, text: nil)
        if let text = autoSendText {
            autoSendText = nil
            try? await send(text: text)
        }
    }

    func end() async {
        await beforeEnd?()
        endCount += 1
        log.append("end")
        reveal?.finish()
        reveal = nil
        channel?.finish()
        channel = nil
    }

    func send(text: String) async throws {
        await beforeSend?()
        if failSend { throw ScriptedFailure() }
        sentTexts.append(text)
        log.append("send(\(text))")
        await run(.text, text: text)
    }

    func updateContext(_ text: String) async throws {
        await beforeUpdateContext?()
        contextUpdates.append(text)
        log.append("context:\(text)")
        await run(.context, text: text)
    }

    struct ScriptedFailure: Error {}

    /// Test hooks: make the matching transport call throw.
    var failSetMicMuted = false
    var failSendToolResult = false
    var failSend = false

    /// Test hooks: awaited at the top of the matching call, so a test can hold it mid-flight.
    var beforeStart: (@MainActor () async -> Void)?
    var beforeEnd: (@MainActor () async -> Void)?
    var beforeUpdateContext: (@MainActor () async -> Void)?
    var beforeSetMicMuted: (@MainActor (Bool) async -> Void)?
    var beforeSend: (@MainActor () async -> Void)?

    func setMicMuted(_ muted: Bool) async throws {
        await beforeSetMicMuted?(muted)
        if failSetMicMuted { throw ScriptedFailure() }
        micMutedStates.append(muted)
        log.append("mic(\(muted))")
    }

    func pauseAgentSpeech(_ paused: Bool) async throws {
        agentSpeechPausedStates.append(paused)
        log.append("agentSpeech(\(paused ? "paused" : "resumed"))")
    }

    /// Resolves a previously pending call. Immediate replies are recorded from the handler's return value.
    func sendToolResult(callID: String, reply: AgentToolReply) async throws {
        if failSendToolResult { throw ScriptedFailure() }
        toolReplies[callID] = reply
        sentToolResults.append(callID)
        log.append("toolResult(\(callID))")
    }

    func answerMCPApproval(callID: String, approved: Bool) async throws {
        mcpApprovals[callID] = approved
        log.append("mcpApproval(\(callID),\(approved))")
    }

    private func run(_ trigger: AgentScript.Trigger, text: String?) async {
        for step in script.steps where step.on == trigger {
            if let match = step.match, let text, !text.localizedCaseInsensitiveContains(match) { continue }
            if step.match != nil, text == nil { continue }
            for emission in step.emit { await emit(emission, text: text ?? "") }
        }
        await settle()
    }

    /// Plays `emissions` now, as if the agent did them mid-call unprompted (its "still there?", say), then waits
    /// until they are applied. For tests.
    func play(_ emissions: [AgentScript.Emission]) async {
        for emission in emissions { await emit(emission, text: "") }
        await settle()
    }

    private func emit(_ emission: AgentScript.Emission, text: String) async {
        let yield = { (event: AgentTransportEvent) in self.channel?.yield(event) }
        switch emission {
        case .phase(let phase): yield(.phase(phase))
        case .activity(let activity):
            reveal?.activityChanged(activity)
            yield(.activity(activity))
        case .agent(let body, let final):
            let id = agentItemID ?? nextID("agent")
            agentItemID = final ? nil : id
            let words = body.replacingOccurrences(of: "{text}", with: text)
            let entries = [AgentHistoryEntry(id: id, kind: .agent(words, isFinal: final))]
            let shown = reveal?.shown(entries) ?? entries
            yield(.transcript(AgentTranscriptMapper.map(shown, toolStatuses: [:], toolSummaries: [:])))
        case .user(let body, let final):
            // Through the reader, as the SDK's history is, each update under a new id as the SDK gives it.
            let words = body.replacingOccurrences(of: "{text}", with: text)
            let message = AgentHistoryMessage(id: nextID("user"), text: words, isFinal: final, eventID: counter)
            yield(.transcript(AgentTranscriptMapper.map(
                historyReader.entries(from: [.user(message)]), toolStatuses: [:], toolSummaries: [:])))
        case .toolCall(let id, let name, let arguments):
            await settle()
            let call = AgentToolCall(id: id, name: name, arguments: arguments.jsonData, expectsResponse: true)
            if let reply = await toolHandler?(call), reply != .pending { toolReplies[id] = reply }
        case .audioLevel(let level): yield(.audioLevel(level))
        case .mcpApproval(let id, let name, let arguments):
            let call = AgentToolCall(id: id, name: name, arguments: arguments.jsonData, expectsResponse: true)
            yield(.mcpApprovalRequested(AgentMCPApproval(call: call)))
        case .delay(let milliseconds):
            await settle()
            try? await Task.sleep(for: .milliseconds(milliseconds))
        default:
            await emitInterruption(emission, text: text)
        }
    }

    /// The emissions of a spoken conversation that interrupt or pace it.
    private func emitInterruption(_ emission: AgentScript.Emission, text: String) async {
        switch emission {
        case .speech(let body, let msPerCharacter):
            let spoken = body.replacingOccurrences(of: "{text}", with: text)
            reveal?.receive(AgentSpeechAlignment(evenly: spoken, secondsPerCharacter: Double(msPerCharacter) / 1000))
        case .cutIn:
            reveal?.interrupt()
        case .interruption:
            await settle()
            notificationCenter.post(
                name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        default:
            break
        }
    }

    private func nextID(_ prefix: String) -> String {
        counter += 1
        return "script-\(prefix)-\(counter)"
    }

    private func settle() async {
        await channel?.applied()
        for _ in 0..<5 { await Task.yield() }
    }
}

/// The scripted events, buffered for one consumer. The consumer asks for the next event only after it has
/// applied the last (a `for await` loop's body runs first), so every event it took before asking is applied.
@MainActor private final class ScriptedEventChannel {
    /// Set when someone takes the stream; with no consumer there is nothing to wait for.
    var hasConsumer = false
    private var buffer: [AgentTransportEvent] = []
    private var waitingConsumer: CheckedContinuation<AgentTransportEvent?, Never>?
    private var settleWaiters: [CheckedContinuation<Void, Never>] = []
    private var emitted = 0
    private var taken = 0
    private var appliedCount = 0
    private var finished = false

    private(set) lazy var stream = AsyncStream<AgentTransportEvent>(unfolding: { [weak self] in
        await self?.next()
    })

    private var isSettled: Bool { finished || !hasConsumer || appliedCount >= emitted }

    func yield(_ event: AgentTransportEvent) {
        guard !finished else { return }
        emitted += 1
        if let consumer = waitingConsumer {
            waitingConsumer = nil
            taken += 1
            consumer.resume(returning: event)
        } else {
            buffer.append(event)
        }
    }

    func finish() {
        finished = true
        waitingConsumer?.resume(returning: nil)
        waitingConsumer = nil
        resumeSettleWaiters()
    }

    /// Returns once the consumer has applied every event emitted so far, the stream has finished, or five
    /// seconds have gone by: a consumer that stops reading without `end` holds the script up, it doesn't hang it.
    func applied() async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        guard !isSettled else { return }
        let timeout = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            self?.resumeSettleWaiters()
        }
        while !isSettled, ContinuousClock.now < deadline {
            await withCheckedContinuation { settleWaiters.append($0) }
        }
        timeout.cancel()
    }

    private func next() async -> AgentTransportEvent? {
        appliedCount = taken
        if isSettled { resumeSettleWaiters() }
        if !buffer.isEmpty {
            taken += 1
            return buffer.removeFirst()
        }
        if finished { return nil }
        return await withCheckedContinuation { waitingConsumer = $0 }
    }

    private func resumeSettleWaiters() {
        let waiters = settleWaiters
        settleWaiters = []
        waiters.forEach { $0.resume() }
    }
}
