import Foundation

// The voice agent's check-ins after silence (`AgentCheckInScheduler`): how they start voice, what they compare, and
// what Talk now carries on.
extension VoiceMuxRootModel {
    func configureAgentCheckIn() {
        // On the dock, carrying the quiet conversation on, through the microphone's coordinator as every voice start.
        agentCheckIn.startVoice = { [weak agentAudio] carryOn in
            await agentAudio?.startVoice(presentation: .docked, carryingOn: carryOn)
        }
        agentAudio.carryOnStandby = { [weak agentCheckIn] in
            agentCheckIn?.isStandingBy == true ? AgentCheckIn.carryOn : nil
        }
        agentCheckIn.screenFingerprint = { [weak self] in self?.agentScreenFingerprint() ?? 0 }
        agentCheckIn.isEnabled = { AgentCheckInSettingsRow.isEnabled() }
    }
}
