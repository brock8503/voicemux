import Foundation

/// How the agent should talk, sent to every conversation once it is live and before anything else it is told
/// (`AgentSession`). The agent's own prompt lives in ElevenLabs and isn't the app's to change, so this goes as a
/// contextual update rather than an override.
enum AgentStyleInstruction {
    static let text = """
        Style for this whole conversation: answer directly, engineer to engineer. No greetings, preamble, \
        pleasantries, filler or sign-offs. Lead with the answer or the action, then only the detail that matters. \
        Keep spoken replies short.
        """
}
