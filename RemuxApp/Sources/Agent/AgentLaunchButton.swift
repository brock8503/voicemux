import SwiftUI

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

/// The launch button floating over the terminal. While the dock is on screen the dock's orb is the way in, so
/// this one steps aside; once the dock is swiped away it comes back, with its live dot.
struct AgentFloatingLaunchButton: View {
    @ObservedObject var agent: AgentSession

    var body: some View {
        if !AgentDockView.isShown(phase: agent.phase, presentation: agent.presentation) {
            AgentLaunchButton(agent: agent)
                .ghosttyChromeGlass(in: Circle(), isInteractive: true)
                .padding(.top, 8)
                .padding(.trailing, 12)
        }
    }
}
