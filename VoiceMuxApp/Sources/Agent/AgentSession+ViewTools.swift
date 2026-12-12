import Foundation

// The agent's `set_agent_view` and `end_conversation` (`AgentViewTools`), answered by the session.
extension AgentSession {
    /// Moves the agent to the pill or the half drawer, as the user's drag would.
    func setAgentView(_ call: AgentToolCall) -> AgentToolReply {
        do {
            let view = try AgentViewTools.view(from: call.arguments)
            presentation = view.presentation
            VoiceMuxLog.info(.agent, "tool.setView", ["view": view.rawValue])
            return .result(try AgentToolOutput(["ok": .bool(true), "view": .string(view.rawValue)]).jsonString())
        } catch {
            return .failure(message: error.localizedDescription, userRejected: false)
        }
    }

    /// Answers ok at once, then ends this conversation once the agent's goodbye is over
    /// (`AgentViewTools.shouldEnd`), as the user's X does. A conversation that ends or is replaced first is left
    /// alone.
    func endAfterGoodbye() -> AgentToolReply {
        let ending = conversation
        VoiceMuxLog.info(.agent, "tool.endConversation")
        Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            var hasSpoken = false
            while let self, self.conversation == ending {
                hasSpoken = hasSpoken || self.activity == .speaking
                if AgentViewTools.shouldEnd(elapsed: clock.now - start, activity: self.activity, hasSpoken: hasSpoken) {
                    await self.end()
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        return .result((try? AgentToolOutput(["ok": .bool(true)]).jsonString()) ?? "{\"ok\":true}")
    }
}
