import AVFAudio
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

    var events: AsyncStream<AgentTransportEvent> {
        if let stream { return stream }
        let (stream, continuation) = AsyncStream.makeStream(of: AgentTransportEvent.self)
        self.stream = stream
        self.continuation = continuation
        return stream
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
        _ = events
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
        continuation?.finish()
        continuation = nil
        stream = nil
    }

    func send(text: String) async throws {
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
        case .mcpApproval(let id, let name, let arguments):
            let call = AgentToolCall(id: id, name: name, arguments: arguments.jsonData, expectsResponse: true)
            yield(.mcpApprovalRequested(AgentMCPApproval(call: call)))
        case .delay(let milliseconds):
            await settle()
            try? await Task.sleep(for: .milliseconds(milliseconds))
        case .interruption:
            await settle()
            notificationCenter.post(
                name: AVAudioSession.interruptionNotification, object: nil,
                userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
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
