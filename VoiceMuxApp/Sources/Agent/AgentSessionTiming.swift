import Foundation

/// How long `AgentSession` waits on a conversation, and the words it shows when one fails or carries on.
extension AgentSession {
    /// How long the dock shows the end or error line before it goes.
    static let defaultEndedLineDuration: Duration = .seconds(4)

    /// How long the end or error line stays: `VOICEMUX_UI_TEST_AGENT_ENDED_LINE_MS` in DEBUG and live UI testing
    /// builds, for UI tests that look for a line a busy runner could miss in 4 s; else the default.
    static func endedLineDuration(environment: [String: String] = VoiceMuxProcessEnvironment.current) -> Duration {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if let value = environment["VOICEMUX_UI_TEST_AGENT_ENDED_LINE_MS"].flatMap(Int.init), value >= 0 {
            return .milliseconds(value)
        }
#endif
        return defaultEndedLineDuration
    }
    /// How long a conversation may stay connecting before it fails instead of hanging.
    static let connectTimeout: Duration = .seconds(20)
    static let voiceConnectTimeoutMessage = "Couldn't connect. Check the microphone and try again."
    static let textConnectTimeoutMessage = "Couldn't connect to the agent. Try again."
    /// The divider's words, where a text conversation carries on by voice.
    static let switchedToVoice = AgentCarryOn.switchedToVoice.divider
    /// How many of the text conversation's latest messages the voice one is told of.
    static let carriedMessageLimit = 10
}
