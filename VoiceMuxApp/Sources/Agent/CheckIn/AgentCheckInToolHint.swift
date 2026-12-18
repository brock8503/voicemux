import Combine
import Foundation

/// Tells a voice call whether it can check back on its own, once the call is live and check-ins are on, from what
/// the agent upkeep found (`ElevenLabsAgentUpkeep.callCheckInTool`). Before, the tool's description was the only
/// hint, and an agent with no `schedule_check_in` (no API key saved, so never synced) told a user asking for a
/// check-in that it couldn't run a timer (user, 2026-12-17). With the tool on the call the agent is told to use it;
/// without, it is told why it can't, so it never promises a check-in it can't schedule; unknown, nothing is said.
/// One `checkIn.toolHint` line per call says which.
@MainActor
final class AgentCheckInToolHint {
    static let onCall = """
        You can check back on your own. When the user asks you to check back or to tell them when something is \
        done, or a build, a deploy or another agent will take a while, call schedule_check_in with after_seconds \
        and a reason, say you'll check back, then stop talking. Don't ask the user to remind you. cancel_check_in \
        cancels it.
        """
    static let noKey = """
        You can't check back on your own in this conversation: check-ins need an ElevenLabs API key saved in \
        VoiceMux's Settings, under ElevenLabs, and none is. If the user asks you to check back later, say that in \
        one sentence, and that they can ask you to look again whenever they like.
        """
    static let nextCall = """
        You can't check back on your own in this conversation; check-ins start working from the next one. If the \
        user asks you to check back later, say that in one sentence.
        """

    /// What the call is told, by what the upkeep found; nil for nothing.
    static func text(for tool: ElevenLabsAgentUpkeep.CheckInTool) -> String? {
        switch tool {
        case .onCall: onCall
        case .noKey: noKey
        case .nextCall: nextCall
        case .unknown: nil
        }
    }

    private let session: AgentSession
    private let isEnabled: @MainActor () -> Bool
    private let checkInTool: @MainActor () async -> ElevenLabsAgentUpkeep.CheckInTool
    private var observation: AnyCancellable?
    private var telling: Task<Void, Never>?

    init(
        session: AgentSession,
        isEnabled: @escaping @MainActor () -> Bool,
        checkInTool: @escaping @MainActor () async -> ElevenLabsAgentUpkeep.CheckInTool = {
            await ElevenLabsAgentUpkeep.shared.callCheckInTool()
        }
    ) {
        self.session = session
        self.isEnabled = isEnabled
        self.checkInTool = checkInTool
        // @Published sends before the value lands, so the new phase is the one given.
        observation = session.$phase.sink { [weak self] in self?.phaseChanged($0) }
    }

    /// The task telling the call that just went live, for tests.
    var pending: Task<Void, Never>? { telling }

    private func phaseChanged(_ phase: AgentPhase) {
        guard phase == .live, session.mode == .voice, isEnabled() else { return }
        telling?.cancel()
        telling = Task { [weak self] in
            guard let self else { return }
            let tool = await checkInTool()
            guard !Task.isCancelled, session.phase == .live else { return }
            VoiceMuxLog.info(.agent, "checkIn.toolHint", ["tool": tool.rawValue])
            if let text = Self.text(for: tool) { await session.pushContext(text) }
        }
    }
}
