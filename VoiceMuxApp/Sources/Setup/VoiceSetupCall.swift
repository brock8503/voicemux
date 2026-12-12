import Combine
import Foundation
import Observation

/// The Voice step's test call: a real voice conversation through the app's agent session, kept out of sight under
/// the wizard (`presentation: .hidden`), so the page shows its progress itself. It passes once the agent has said a
/// line of its own, its greeting: the agent ID, the network and the audio all work. The user hangs up, or it ends
/// itself `liveLimit` after it went live, and it ends when the page goes away.
@MainActor @Observable final class VoiceSetupCall {
    enum State: Equatable {
        case idle
        case connecting
        case live
        case failed(String)
        case ended
    }

    /// What the session reports: its phase, and how many final lines the agent has said.
    struct Update: Equatable {
        let phase: AgentPhase
        let agentLines: Int
    }

    /// How long a call goes on after going live before it ends itself.
    static let liveLimit: Duration = .seconds(20)

    private(set) var state = State.idle
    /// The agent answered during this call: the test passed.
    private(set) var heard = false

    private let launch: @MainActor () async -> Void
    private let end: @MainActor () async -> Void
    private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private var subscription: AnyCancellable?
    @ObservationIgnored private var latest = Update(phase: .idle, agentLines: 0)
    /// The agent's lines when the call started: a text conversation it carries on may have some already.
    @ObservationIgnored private var linesAtStart = 0
    @ObservationIgnored private var limitTask: Task<Void, Never>?
    /// The session has reported this call's own connecting: an end or failure before it is the last conversation's.
    @ObservationIgnored private var sawThisCall = false

    init(
        updates: AnyPublisher<Update, Never>,
        launch: @escaping @MainActor () async -> Void,
        end: @escaping @MainActor () async -> Void,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.launch = launch
        self.end = end
        self.sleep = sleep
        subscription = updates.sink { [weak self] update in
            MainActor.assumeIsolated { self?.observe(update) }
        }
    }

    /// The app's agent session, launched for voice with nothing on screen.
    convenience init(agent: AgentSession) {
        self.init(
            updates: agent.$phase.combineLatest(agent.$transcript.map(Self.finalAgentLines))
                .map { Update(phase: $0, agentLines: $1) }
                .eraseToAnyPublisher(),
            launch: { [weak agent] in await agent?.launch(mode: .voice, presentation: .hidden) },
            end: { [weak agent] in await agent?.end(reason: "Setup test call ended.") }
        )
    }

    static func finalAgentLines(_ transcript: [AgentTranscriptItem]) -> Int {
        transcript.reduce(0) { count, item in
            if case .agent(_, _, true) = item { return count + 1 }
            return count
        }
    }

    var isOnCall: Bool { state == .connecting || state == .live }

    /// Starts a call, unless one is on.
    func start() {
        guard !isOnCall else { return }
        state = .connecting
        heard = false
        sawThisCall = false
        linesAtStart = latest.agentLines
        Task { await launch() }
    }

    /// Ends the call. Nothing when none is on.
    func hangUp() {
        guard isOnCall else { return }
        limitTask?.cancel()
        limitTask = nil
        finish(.ended)
        Task { await end() }
    }

    private func observe(_ update: Update) {
        latest = update
        guard isOnCall else { return }
        if update.phase == .connecting || update.phase == .live { sawThisCall = true }
        guard sawThisCall else { return }
        if update.agentLines > linesAtStart, !heard {
            heard = true
            VoiceMuxLog.info(.settings, "setup.voice.call", ["outcome": "heard"])
        }
        switch update.phase {
        case .live where state == .connecting:
            state = .live
            limitTask = Task { [weak self, sleep] in
                await sleep(Self.liveLimit)
                guard !Task.isCancelled else { return }
                self?.hangUp()
            }
        case .failed(let message):
            limitTask?.cancel()
            finish(.failed(message))
        case .ended:
            limitTask?.cancel()
            finish(.ended)
        case .idle, .connecting, .live:
            break
        }
    }

    private func finish(_ final: State) {
        state = final
        if case .failed(let message) = final {
            Self.logFailure(message)
        } else if !heard {
            VoiceMuxLog.info(.settings, "setup.voice.call", ["outcome": "endedEarly"])
        }
    }

    /// Logs a failed call with why, when a private agent's token endpoint was the cause: the reason's name and the
    /// status, never the message, whose words come from the SDK.
    private static func logFailure(_ message: String) {
        let failure = AgentTokenFailure.named(in: message)
        let reason = failure?.logReason ?? "other"
        if let status = failure?.status {
            VoiceMuxLog.error(
                .settings, "setup.voice.call.failed", ["outcome": "failed", "reason": reason, "status": status]
            )
        } else {
            VoiceMuxLog.error(.settings, "setup.voice.call.failed", ["outcome": "failed", "reason": reason])
        }
    }
}
