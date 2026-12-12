import Foundation

// The voice agent's check-ins after silence (`AgentCheckInScheduler`): how they start voice, what they compare, and
// the first words a conversation opens with.
extension VoiceMuxRootModel {
    func configureAgentCheckIn() {
        // On the dock, carrying the quiet conversation on, through the microphone's coordinator as every voice start.
        agentCheckIn.startVoice = { [weak agentAudio] carryOn in
            await agentAudio?.startVoice(presentation: .docked, carryingOn: carryOn) ?? false
        }
        agentCheckIn.isDictating = { [weak agentAudio] in agentAudio?.isDictating == true }
        agentAudio.carryOnStandby = { [weak agentCheckIn] in
            agentCheckIn?.isStandingBy == true ? AgentCheckIn.carryOn : nil
        }
        agentCheckIn.screenFingerprint = { [weak self] in self?.agentScreenFingerprint() ?? 0 }
        agentCheckIn.isEnabled = { AgentCheckInSettingsRow.isEnabled() }
    }

    /// `remux_opening`, for an agent whose first message is `{{remux_opening}}`: a check-in's words, else the
    /// greeting the prompt editor kept when it made that change (empty when it didn't, as the agent then ignores it).
    func agentOpeningVariable() -> String {
        agentCheckIn.takeOpening()
            ?? ElevenLabsCheckInOpening.greeting(agentID: agentConfiguration?.agentID ?? "")
    }
}
