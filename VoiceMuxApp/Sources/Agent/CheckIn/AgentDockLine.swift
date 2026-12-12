import SwiftUI

/// The dock's line: what the agent says or does, or in standby when it checks back in, counting down by the minute.
/// The orb beside it talks now, carrying the quiet conversation on, and the X stops the check-ins.
struct AgentDockLine: View {
    let line: String
    let phase: AgentPhase
    @Environment(\.agentCheckIn) private var checkIn

    var body: some View {
        if let checkIn, checkIn.isStandingBy, phase != .live, phase != .connecting {
            // Redrawn at each minute's start, counting from now: the entry's date is that minute's start, up to a
            // minute back, which would round the first "2 min" up to 3.
            TimelineView(.everyMinute) { _ in
                text(checkIn.standbyLine(at: .now) ?? line)
            }
        } else {
            text(line)
        }
    }

    private func text(_ line: String) -> some View {
        Text(line)
            .font(VoiceMuxFont.font(.subheadline))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityIdentifier("agent.dock.line")
    }
}

private struct AgentCheckInKey: EnvironmentKey {
    static let defaultValue: AgentCheckInScheduler? = nil
}

extension EnvironmentValues {
    /// The voice agent's check-ins after silence; nil where there is no agent.
    var agentCheckIn: AgentCheckInScheduler? {
        get { self[AgentCheckInKey.self] }
        set { self[AgentCheckInKey.self] = newValue }
    }
}
