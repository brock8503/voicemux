import Foundation

/// The agent's memory of earlier conversations, for `AgentSession`: it keeps each conversation that ends, tells a
/// new one what it remembers, and compacts in the background once a conversation ends. While "Remember
/// conversations" is off (`isEnabledKey`) it neither keeps nor tells, and deletes nothing. It also saves each
/// conversation that ends to the user's chat history (`chatLog`) while "Save chat history" is on; the agent never
/// reads that.
@MainActor final class AgentHistoryKeeper {
    /// The `UserDefaults` key of Settings' "Remember conversations"; on when unset.
    static let isEnabledKey = "agent.remembersConversations"

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: isEnabledKey) as? Bool ?? true
    }

    private let store: AgentHistoryStore
    private let chatLog: AgentChatLogStore?
    private let defaults: UserDefaults
    private let summarizer: @MainActor () -> (any AgentHistorySummarizing)?
    private let now: () -> Date
    /// Bumped by `clear` and `record`, so a compaction that was summarizing meanwhile doesn't write over them.
    private var generation = 0
    private(set) var compaction: Task<Void, Never>?

    init(
        store: AgentHistoryStore,
        chatLog: AgentChatLogStore? = nil,
        defaults: UserDefaults = .standard,
        summarizer: @escaping @MainActor () -> (any AgentHistorySummarizing)? = { AgentHistorySummarizers.onDevice() },
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.chatLog = chatLog
        self.defaults = defaults
        self.summarizer = summarizer
        self.now = now
    }

    /// A keeper of `store` that also saves the user's chat history, or none without a store.
    static func keeping(_ store: AgentHistoryStore?) -> AgentHistoryKeeper? {
        store.map { AgentHistoryKeeper(store: $0, chatLog: .shared) }
    }

    var isEnabled: Bool { Self.isEnabled(in: defaults) }

    /// Whether a conversation that ends goes to the user's chat history.
    var savesChatLog: Bool { chatLog != nil && AgentChatLogSettings.isOn(in: defaults) }

    /// What a new conversation is told of earlier ones; nil when there are none or remembering is off.
    func memory() -> String? {
        guard isEnabled else { return nil }
        return AgentHistoryMemory.text(store.load(), now: now())
    }

    /// Tells a conversation that just went live what it remembers; the log has its size, never its words.
    func tell(_ transport: any AgentTransport) async {
        guard let memory = memory() else { return }
        do {
            try await transport.updateContext(memory)
            VoiceMuxLog.info(.agent, "context.memorySent", ["tokens": AgentHistoryText.tokens(memory)])
        } catch {
            VoiceMuxLog.error(.agent, "context.memoryFailed", error: error)
        }
    }

    /// The answer to a `recall_history` call: a search of the kept turns, or a note that remembering is off.
    func recall(_ arguments: Data) -> AgentToolReply {
        do {
            let output = isEnabled ? try AgentHistoryRecall.output(store.load(), arguments: arguments, now: now())
                : AgentHistoryRecall.off
            return .result(try output.jsonString())
        } catch {
            return .failure(message: error.localizedDescription, userRejected: false)
        }
    }

    /// Keeps what `transcript` holds that `recording` hasn't kept yet, as its conversation ends or fails: in the
    /// agent's memory while that is on, and in the user's chat history while that is on, built once for both. Its
    /// items count as kept for both, so memory turned on mid-conversation keeps only what is said after.
    func record(_ transcript: [AgentTranscriptItem], noted recording: inout AgentHistoryRecording) {
        let remembers = isEnabled, saves = savesChatLog
        guard remembers || saves else { return }
        let endedAt = now()
        guard let ended = recording.conversation(from: transcript, at: endedAt) else { return }
        if remembers { record(ended) }
        if saves, let chatLog {
            chatLog.append(AgentChatLogConversation(ended, window: recording.window, endedAt: endedAt))
        }
    }

    /// Keeps a conversation that ended, then compacts in the background; nothing waits on it.
    func record(_ conversation: AgentHistoryConversation) {
        guard isEnabled else { return }
        store.append(conversation)
        generation += 1
        let started = generation
        compaction = Task { [weak self] in await self?.compact(since: started) }
    }

    /// Deletes every turn and the summary.
    func clear() {
        generation += 1
        compaction?.cancel()
        store.clear()
    }

    private func compact(since started: Int) async {
        let clears = store.clearCount
        let history = store.load()
        let (compacted, outcome) = await AgentHistoryCompactor.compact(history, summarizer: summarizer(), now: now())
        let turns = history.turns.count
        switch outcome {
        case .notNeeded:
            return
        case .compacted:
            guard generation == started, store.clearCount == clears, !Task.isCancelled else { return }
            store.save(compacted)
            VoiceMuxLog.info(.agent, "history.compacted", [
                "turns": turns, "covered": compacted.compaction?.coveredTurnCount ?? 0
            ])
        case .unavailable:
            VoiceMuxLog.info(.agent, "history.compactionUnavailable", ["turns": turns])
        case .failed:
            VoiceMuxLog.error(.agent, "history.compactionFailed", ["turns": turns])
        }
    }
}

/// What `AgentSession` notes about the conversation on screen for its history: when and where it started, when
/// each transcript item arrived, each tool call's targets, and which items are already kept.
struct AgentHistoryRecording {
    private var startedAt = Date()
    private var server: String?
    private var session: String?
    /// The window on screen when it started, scrubbed; for the chat history only.
    private(set) var window: String?
    private var times: [String: Date] = [:]
    private var targets: [String: [String]] = [:]
    private var kept: Set<String> = []

    /// A new transcript: where the screen was, from the conversation's dynamic variables.
    mutating func begin(context: [String: String], at date: Date = Date()) {
        self = AgentHistoryRecording()
        startedAt = date
        server = context["remux_server"].flatMap { $0.isEmpty ? nil : $0 }
        session = context["remux_session"].flatMap { $0.isEmpty ? nil : $0 }
        window = context["remux_window"].flatMap { $0.isEmpty ? nil : AgentSecretRedactor().scrub($0) }
    }

    mutating func arrived(_ id: String, at date: Date = Date()) {
        if times[id] == nil { times[id] = date }
    }

    mutating func called(_ id: String, arguments: Data) {
        targets[id] = AgentHistoryConversation.targets(ofArguments: arguments)
    }

    /// A voice conversation carried the transcript on, renaming each item `prefix` + its id.
    mutating func carried(prefix: String) {
        times = Dictionary(uniqueKeysWithValues: times.map { (prefix + $0.key, $0.value) })
        targets = Dictionary(uniqueKeysWithValues: targets.map { (prefix + $0.key, $0.value) })
        kept = Set(kept.map { prefix + $0 })
    }

    /// The transcript's items not yet kept, as a conversation to keep; they count as kept from now on.
    mutating func conversation(
        from transcript: [AgentTranscriptItem], at date: Date = Date()
    ) -> AgentHistoryConversation? {
        let fresh = transcript.filter { !kept.contains($0.id) }
        guard let conversation = AgentHistoryConversation(
            transcript: fresh, startedAt: startedAt, endedAt: date, server: server, session: session, times: times,
            targets: targets
        ) else { return nil }
        kept.formUnion(fresh.map(\.id))
        return conversation
    }
}
