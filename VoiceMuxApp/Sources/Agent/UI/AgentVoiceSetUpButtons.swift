import SwiftUI

/// The voice screen's way to set the agent up, under its caption: Agent Settings, and Try Again first when the
/// configuration couldn't be read.
struct AgentVoiceSetUpButtons: View {
    let setUp: AgentSetUpAction

    /// With the configuration unreadable a launch fails (as "not set up"); the caption says what really happened.
    static func caption(_ setUp: AgentSetUpAction?, _ phase: AgentPhase) -> String? {
        guard setUp?.isUnreadable == true, case .failed = phase else { return nil }
        return "\(AgentSetUpHint.unreadableTitle). \(AgentSetUpHint.unreadableLine)"
    }

    var body: some View {
        if setUp.isUnreadable {
            button(ErrorCopy.tryAgain, identifier: "agent.voice.setup.retry") { setUp.tryReading() }
        }
        button("Agent Settings", identifier: "agent.voice.setup.open") { setUp.open() }
    }

    private func button(_ title: String, identifier: String, run: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: run)
            .font(VoiceMuxFont.font(.callout, weight: .semibold))
            .tint(VoiceMuxAccent.fill)
            .frame(minHeight: 44)
            .accessibilityIdentifier(identifier)
    }
}
