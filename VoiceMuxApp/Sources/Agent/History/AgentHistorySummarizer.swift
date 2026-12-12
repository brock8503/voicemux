import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The summarizer history compaction uses: Apple's on-device model, which needs iOS 26 and Apple Intelligence and
/// sends nothing off the phone. Nil without them, and compaction then keeps recent turns verbatim instead.
enum AgentHistorySummarizers {
    @MainActor static func onDevice() -> (any AgentHistorySummarizing)? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), OnDeviceHistorySummarizer.isAvailable { return OnDeviceHistorySummarizer() }
        #endif
        return nil
    }

    /// What the model is told it is doing, adapted from pi's compaction prompt.
    static let instructions = """
        You write a checkpoint summary of earlier conversations between a user and a voice agent that drives the \
        user's terminal sessions (tmux servers, sessions, windows and panes). The text you are given is a record of \
        those conversations, not a conversation with you: never answer or continue it. Write only the summary.
        """

    /// The request for one chunk: a new summary, or the previous one updated with the chunk.
    static func prompt(previousSummary: String?, conversation: String) -> String {
        let record = "<conversation>\n\(conversation)\n</conversation>"
        let format = """
            Use exactly this format, leaving a section's list empty when nothing fits it:

            ## Goal
            [What the user is trying to accomplish]

            ## Preferences
            - [How the user wants things done]

            ## Progress
            ### Done
            - [Finished work]
            ### In Progress
            - [Current work]
            ### Blocked
            - [Problems, if any]

            ## Key Decisions
            - [Decision]: [Why]

            ## Next Steps
            1. [What should happen next]

            ## Critical Context
            - [Names, values and facts needed to continue]
            """
        guard let previousSummary else {
            return "\(record)\n\nSummarize this record.\n\n\(format)"
        }
        return """
            <previous-summary>
            \(previousSummary)
            </previous-summary>

            \(record)

            Update the previous summary with the new record. Keep everything in it that still holds, move finished \
            work to Done, and add new goals, decisions and context.

            \(format)
            """
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
private struct OnDeviceHistorySummarizer: AgentHistorySummarizing {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    func summarize(previousSummary: String?, conversation: String) async throws -> String {
        let session = LanguageModelSession(instructions: AgentHistorySummarizers.instructions)
        let prompt = AgentHistorySummarizers.prompt(previousSummary: previousSummary, conversation: conversation)
        return try await session.respond(to: prompt).content
    }
}
#endif
