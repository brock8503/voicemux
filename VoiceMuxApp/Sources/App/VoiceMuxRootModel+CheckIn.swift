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
        agentAudio.carryOnStandby = { [weak agentCheckIn] in agentCheckIn?.userStartsVoice() }
        agentCheckIn.screenFingerprint = { [weak self] in self?.agentScreenFingerprint() ?? 0 }
        agentCheckIn.isEnabled = { AgentCheckInSettingsRow.isEnabled() }
        agentCheckIn.isOnPhoneCall = { AgentPhoneCalls.isActive }
    }

    /// The agent was switched or removed (Settings, the setup wizard): standby and its check-ins belonged to the
    /// old one. Left running, the next check-in reopened the old conversation on the new agent, or, with none,
    /// showed "set up the agent" full screen at every step of the backoff.
    func agentConfigurationChanged(from old: AgentConfiguration?) {
        guard Self.agentChangeEndsCheckIns(from: old, to: agentConfiguration) else { return }
        agentCheckIn.stop()
    }

    /// A different agent, or none, after one: not the first read at launch, nor a change to the same agent's
    /// other settings.
    nonisolated static func agentChangeEndsCheckIns(
        from old: AgentConfiguration?, to new: AgentConfiguration?
    ) -> Bool {
        guard let old else { return false }
        return old.agentID != new?.agentID
    }

    /// `remux_opening`, for an agent whose first message is `{{remux_opening}}`: a check-in's words, else the
    /// greeting the prompt editor kept when it made that change (empty when it didn't, as the agent then ignores it).
    func agentOpeningVariable() -> String {
        let agentID = agentConfiguration?.agentID ?? ""
        guard let words = agentCheckIn.takeOpening() else { return ElevenLabsCheckInOpening.greeting(agentID: agentID) }
        // A check-in's words went out: whether the agent will say them (its first message is the placeholder), as
        // this iPhone last saw it. Never the words or the agent.
        let speaksFirst = ElevenLabsCheckInOpening.speaksFirst(agentID: agentID)
        VoiceMuxLog.info(.agent, "checkIn.opening", ["speaksFirst": speaksFirst])
        return words
    }
}
