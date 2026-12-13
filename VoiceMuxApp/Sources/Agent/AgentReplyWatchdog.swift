import Combine
import Foundation
import Observation

/// Notices a typed message the agent never answers: the provider stalled mid-reply, and without this the drawer
/// said "Thinking…" for good. A line from the agent or a tool call is an answer; a tool call that finishes owes
/// one again. After `limit` with none, `unanswered` holds the message, for the drawer to offer Try Again. Only a
/// text conversation is watched: a voice one has the user's own voice to try again with.
@MainActor @Observable
final class AgentReplyWatchdog {
    /// How long a message waits for an answer: well past a slow model's first words. UI tests (debug builds only)
    /// set their own.
    static var limit: TimeInterval {
        #if DEBUG
        let override = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_REPLY_LIMIT_S"]
        if let seconds = override.flatMap(TimeInterval.init) {
            return seconds
        }
        #endif
        return 45
    }

    /// The message the agent hasn't answered, once `limit` has passed; nil otherwise.
    private(set) var unanswered: String?

    @ObservationIgnored private let session: AgentSession
    @ObservationIgnored private let sleep: @MainActor (TimeInterval) async -> Void
    @ObservationIgnored private var observations: Set<AnyCancellable> = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// The message waiting for an answer.
    @ObservationIgnored private var waiting: String?
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var finishedTools: Set<String> = []

    init(
        session: AgentSession,
        sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.session = session
        self.sleep = sleep
        session.$transcript
            .sink { [weak self] transcript in self?.transcriptChanged(transcript) }
            .store(in: &observations)
        session.$phase
            .sink { [weak self] phase in if phase != .live { self?.disarm() } }
            .store(in: &observations)
    }

    /// Sends the unanswered message again.
    func tryAgain() async {
        guard let text = unanswered else { return }
        unanswered = nil
        VoiceMuxLog.info(.agent, "reply.tryAgain")
        await session.send(text)
    }

    private func transcriptChanged(_ transcript: [AgentTranscriptItem]) {
        if transcript.isEmpty { seen = []; finishedTools = [] }
        for item in transcript where !item.id.hasPrefix("earlier-") {
            switch item {
            case .user(let id, let text) where seen.insert(id).inserted:
                guard session.mode == .text else { continue }
                unanswered = nil
                arm(text)
            case .agent(let id, _, _) where seen.insert(id).inserted:
                disarm()
            case .tool(let record):
                if seen.insert(record.id).inserted { disarm() }
                let finished = record.status != .running && record.status != .awaitingApproval
                if finished, finishedTools.insert(record.id).inserted, session.mode == .text {
                    arm(waiting ?? lastUserText(in: transcript))
                }
            default:
                break
            }
        }
    }

    private func lastUserText(in transcript: [AgentTranscriptItem]) -> String? {
        for case .user(_, let text) in transcript.reversed() { return text }
        return nil
    }

    private func arm(_ text: String?) {
        guard let text else { return }
        waiting = text
        timer?.cancel()
        timer = Task { [weak self, sleep] in
            await sleep(Self.limit)
            guard !Task.isCancelled, let self, let waiting = self.waiting else { return }
            VoiceMuxLog.warning(.agent, "reply.timedOut", ["after_s": Int(Self.limit)])
            self.unanswered = waiting
            self.waiting = nil
        }
    }

    private func disarm() {
        timer?.cancel()
        timer = nil
        waiting = nil
        unanswered = nil
    }
}
