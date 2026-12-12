import Foundation

/// Reveals the agent's replies in a voice conversation as they are spoken, one `AgentReplyPacer` per reply.
///
/// A transport passes each history snapshot through `shown(_:)`, which gives the agent's replies the text heard
/// so far, and feeds in the speech's audio alignment, the agent's activity and interruptions. While a reply has
/// more to show, a tick about 20 times a second sends the replies whose text changed to `onChange`.
///
/// Audio alignment carries no reply id, so it goes to the newest reply that is still being spoken; alignment that
/// comes before its reply's text waits for it. Each reply is logged once a newer one starts or the conversation
/// ends: where its timing came from and how many alignment chunks, streamed parts and corrections it had. Counts
/// only, never its words.
@MainActor final class AgentReplyReveal {
    static let tickInterval: Duration = .milliseconds(50)

    var onChange: (@MainActor ([AgentTranscriptItem]) -> Void)?

    private let now: () -> TimeInterval
    private let ticks: Bool
    private var pacers: [String: AgentReplyPacer] = [:]
    /// Reply ids, oldest first.
    private var order: [String] = []
    private var logged: Set<String> = []
    private var waitingAlignment: [(alignment: AgentSpeechAlignment, time: TimeInterval)] = []
    private var isSpeaking = false
    private var lastShown: [String: AgentTranscriptItem] = [:]
    private var ticker: Task<Void, Never>?

    /// `ticks` false leaves ticking to the caller (`tick()`), for tests.
    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, ticks: Bool = true) {
        self.now = now
        self.ticks = ticks
    }

    /// `entries` with each agent reply's text cut to what has been spoken.
    func shown(_ entries: [AgentHistoryEntry]) -> [AgentHistoryEntry] {
        let time = now()
        let shown = entries.map { entry -> AgentHistoryEntry in
            guard case .agent(let text, let isFinal) = entry.kind else { return entry }
            var pacer = pacers[entry.id] ?? newPacer(entry.id, at: time)
            pacer.receive(text: text, isFinal: isFinal, at: time)
            pacers[entry.id] = pacer
            let now = pacer.shown(at: time)
            lastShown[entry.id] = .agent(id: entry.id, text: now.text, isFinal: now.isFinal)
            return AgentHistoryEntry(id: entry.id, kind: .agent(now.text, isFinal: now.isFinal))
        }
        scheduleTicks()
        return shown
    }

    func receive(_ alignment: AgentSpeechAlignment) {
        let time = now()
        guard let id = speakingReply else {
            waitingAlignment.append((alignment, time))
            return
        }
        pacers[id]?.receive(alignment, at: time)
        scheduleTicks()
    }

    func activityChanged(_ activity: AgentActivity) {
        let time = now()
        let speaking = activity == .speaking
        defer { isSpeaking = speaking }
        if speaking, !isSpeaking, let id = speakingReply {
            pacers[id]?.startSpeaking(at: time)
        } else if !speaking, isSpeaking {
            for id in order where pacers[id]?.hasStartedSpeaking == true { pacers[id]?.endSpeaking(at: time) }
        }
        tick()
    }

    /// The user cut in: every reply still being shown stops where it is.
    func interrupt() {
        let time = now()
        for id in order { pacers[id]?.interrupt(at: time) }
        waitingAlignment = []
        tick()
    }

    /// Sends the replies whose shown text changed since they were last shown.
    func tick() {
        let time = now()
        var changed: [AgentTranscriptItem] = []
        for id in order {
            guard let pacer = pacers[id] else { continue }
            let shown = pacer.shown(at: time)
            let item = AgentTranscriptItem.agent(id: id, text: shown.text, isFinal: shown.isFinal)
            guard lastShown[id] != item else { continue }
            lastShown[id] = item
            changed.append(item)
        }
        if !changed.isEmpty { onChange?(changed) }
        scheduleTicks()
    }

    /// Logs every reply not logged yet and stops ticking.
    func finish() {
        ticker?.cancel()
        ticker = nil
        order.forEach(log)
    }

    /// The newest reply, while it hasn't stopped being spoken.
    private var speakingReply: String? {
        guard let id = order.last, let pacer = pacers[id] else { return nil }
        guard !pacer.isInterrupted, !pacer.hasEndedSpeaking else { return nil }
        return id
    }

    private var isRevealing: Bool {
        let time = now()
        return order.contains { id in
            guard let pacer = pacers[id] else { return false }
            return !pacer.shown(at: time).isFinal
        }
    }

    private func newPacer(_ id: String, at time: TimeInterval) -> AgentReplyPacer {
        order.forEach(log)
        order.append(id)
        var pacer = AgentReplyPacer()
        if isSpeaking { pacer.startSpeaking(at: time) }
        for waiting in waitingAlignment { pacer.receive(waiting.alignment, at: waiting.time) }
        waitingAlignment = []
        return pacer
    }

    private func log(_ id: String) {
        guard let pacer = pacers[id], !logged.contains(id) else { return }
        logged.insert(id)
        VoiceMuxLog.info(.agent, "reply.reveal", [
            "source": pacer.source.rawValue,
            "alignment_chunks": pacer.counts.alignmentChunks,
            "parts": pacer.counts.parts,
            "corrections": pacer.counts.corrections,
            "interrupted": pacer.isInterrupted
        ])
    }

    private func scheduleTicks() {
        guard ticks, ticker == nil, isRevealing else { return }
        ticker = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.tickInterval)
            guard let self, !Task.isCancelled else { return }
            self.ticker = nil
            self.tick()
        }
    }
}
