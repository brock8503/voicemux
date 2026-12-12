import Foundation

/// How a check-in speaks first: the agent's first message in ElevenLabs is `{{remux_opening}}`, and every conversation
/// VoiceMux starts sends it, a check-in's words or else the greeting kept on this iPhone. ElevenLabs' placeholders
/// apply only while testing in its dashboard, so the app always sends the variable itself. The change to the agent is
/// the user's, from the Agent Prompt page (`ElevenLabsPromptEditorModel.letCheckInsSpeakFirst`).
enum ElevenLabsCheckInOpening {
    static let variable = "remux_opening"
    static let placeholder = "{{\(variable)}}"
    static let greetingKey = "agent.greeting"

    /// The first message the agent had before check-ins took it over; empty when it had none.
    static func greeting(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: greetingKey) ?? ""
    }

    static func setGreeting(_ greeting: String, _ defaults: UserDefaults = .standard) {
        defaults.set(greeting, forKey: greetingKey)
    }
}

extension ElevenLabsPromptEditorModel {
    /// Whether the first message lets a check-in speak first already.
    var opensWithCheckIns: Bool {
        firstMessage.contains(ElevenLabsCheckInOpening.placeholder)
    }

    /// Lets a check-in speak first: the first message as it is becomes this iPhone's greeting, said at every other
    /// start, and the first message `{{remux_opening}}`. Nothing reaches the agent until Save.
    func letCheckInsSpeakFirst(_ defaults: UserDefaults = .standard) {
        guard !opensWithCheckIns else { return }
        ElevenLabsCheckInOpening.setGreeting(firstMessage.trimmingCharacters(in: .whitespacesAndNewlines), defaults)
        firstMessage = ElevenLabsCheckInOpening.placeholder
        VoiceMuxLog.info(.agent, "agent.config.checkInOpening")
    }
}
