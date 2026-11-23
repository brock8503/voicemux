import SwiftUI

private struct AgentSessionKey: EnvironmentKey {
    static let defaultValue: AgentSession? = nil
}

extension EnvironmentValues {
    /// The app's agent conversation, for the terminal's launch button. Without one there is no button.
    var agentSession: AgentSession? {
        get { self[AgentSessionKey.self] }
        set { self[AgentSessionKey.self] = newValue }
    }
}

/// Starts a text conversation with the agent. While one is live and out of sight, a small dot says so.
struct AgentLaunchButton: View {
    @ObservedObject var agent: AgentSession
    var width: CGFloat = 38
    var height: CGFloat = 36

    var body: some View {
        Button {
            Task { await agent.launch(mode: .text) }
        } label: {
            AgentOrb(level: agent.audioLevel, activity: agent.activity, diameter: 22)
                .overlay(alignment: .topTrailing) {
                    if isLiveAndHidden {
                        Circle()
                            .fill(RemuxAccent.fill)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                            .frame(width: 8, height: 8)
                            .offset(x: 3, y: -3)
                            .accessibilityIdentifier("agent.launch.live-dot")
                    }
                }
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Agent")
        .accessibilityValue(phaseValue)
        .accessibilityIdentifier("agent.launch")
    }

    private var isLiveAndHidden: Bool {
        agent.phase == .live && agent.presentation == .hidden
    }

    private var phaseValue: String {
        switch agent.phase {
        case .connecting: "Connecting"
        case .live: "Connected"
        case .idle, .ended, .failed: "Not connected"
        }
    }
}

/// Stands in for the agent's docked bar until it is built.
struct AgentDockPlaceholder: View {
    @ObservedObject var agent: AgentSession

    var body: some View {
        if agent.presentation == .docked {
            Color.clear
                .frame(height: 0)
                .accessibilityElement()
                .accessibilityLabel("Agent")
                .accessibilityIdentifier("agent.dock")
        }
    }
}
