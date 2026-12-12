import SwiftUI

/// Settings' "Check in after silence" in the Agent section: whether a quiet voice conversation goes to standby and the
/// agent checks back in (`AgentCheckInScheduler`). On by default.
struct AgentCheckInSettingsRow: View {
    static let isEnabledKey = "agent.checksInAfterSilence"
    static let title = "Check in after silence"
    static let help =
        "After 45 seconds of quiet the voice agent hangs up and stands by on the bar, checking back in when something "
        + "changes, at most for 2 hours. Off, a quiet conversation stays open until you end it."

    /// On unless turned off; `bool(forKey:)` reads a launch argument's "NO" too.
    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: isEnabledKey) == nil || defaults.bool(forKey: isEnabledKey)
    }

    @AppStorage(isEnabledKey) private var checksIn = true

    var body: some View {
        Toggle(isOn: $checksIn) {
            Text(Self.title)
            Text(Self.help).voicemuxToggleSubtitle()
        }
        .font(VoiceMuxFont.body)
        .tint(VoiceMuxAccent.fill)
        .accessibilityIdentifier("agent.settings.check-in")
    }
}
