import Foundation

extension VoiceMuxToolCatalog {
    /// The tools `AgentSession` answers itself, since they act on the conversation, not the terminal. Each feature
    /// adds its own line.
    static var sessionTools: [VoiceMuxToolDefinition] {
        [AgentHistoryRecall.definition]
            + AgentViewTools.definitions
            + AgentCheckIn.definitions
    }
}
