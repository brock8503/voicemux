import Foundation

/// How a check-in speaks first: the agent's first message in ElevenLabs is `{{remux_opening}}`, and every conversation
/// VoiceMux starts sends it, a check-in's words or else the greeting kept on this iPhone for that agent. ElevenLabs'
/// placeholders apply only while testing in its dashboard, so the app always sends the variable itself. The change to
/// the agent is the user's, from the Agent Prompt page (`ElevenLabsPromptEditorModel.letCheckInsSpeakFirst`).
enum ElevenLabsCheckInOpening {
    static let variable = "remux_opening"
    static let placeholder = "{{\(variable)}}"
    static let greetingKey = "agent.greeting"

    /// The first message `agentID` had before check-ins took it over; empty when it had none or for another agent.
    static func greeting(agentID: String, _ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: key(agentID)) ?? ""
    }

    static func setGreeting(_ greeting: String, agentID: String, _ defaults: UserDefaults = .standard) {
        defaults.set(greeting, forKey: key(agentID))
    }

    /// Once a save put `{{remux_opening}}` in the first message: the message it replaced is the agent's greeting.
    static func keepGreeting(
        from before: ElevenLabsAgentSettings, savedAs after: ElevenLabsAgentSettings, agentID: String,
        _ defaults: UserDefaults = .standard
    ) {
        guard after.firstMessage.contains(placeholder), !before.firstMessage.contains(placeholder) else { return }
        setGreeting(before.firstMessage.trimmingCharacters(in: .whitespacesAndNewlines), agentID: agentID, defaults)
    }

    static let speaksFirstKey = "agent.opensWithCheckIns"

    /// Notes whether `settings`' first message lets a check-in speak first, as the Agent Prompt page last read or
    /// saved it. Only for the log (`speaksFirst`): the app never reads the agent just to know.
    static func noteFirstMessage(
        _ settings: ElevenLabsAgentSettings, agentID: String, _ defaults: UserDefaults = .standard
    ) {
        defaults.set(settings.firstMessage.contains(placeholder), forKey: "\(speaksFirstKey).\(agentID)")
    }

    /// "yes" or "no" as last noted for `agentID`, "unknown" before the Agent Prompt page has read it on this iPhone.
    static func speaksFirst(agentID: String, _ defaults: UserDefaults = .standard) -> String {
        guard let noted = defaults.object(forKey: "\(speaksFirstKey).\(agentID)") as? Bool else { return "unknown" }
        return noted ? "yes" : "no"
    }

    private static func key(_ agentID: String) -> String {
        "\(greetingKey).\(agentID)"
    }
}

extension ElevenLabsPromptEditorModel {
    /// Whether the first message lets a check-in speak first already.
    var opensWithCheckIns: Bool {
        firstMessage.contains(ElevenLabsCheckInOpening.placeholder)
    }

    /// Lets a check-in speak first: the first message becomes `{{remux_opening}}`. Nothing reaches the agent, nor
    /// is the greeting kept, until Save (`ElevenLabsCheckInOpening.keepGreeting`).
    func letCheckInsSpeakFirst() {
        guard !opensWithCheckIns else { return }
        firstMessage = ElevenLabsCheckInOpening.placeholder
        VoiceMuxLog.info(.agent, "agent.config.checkInOpening")
    }
}
