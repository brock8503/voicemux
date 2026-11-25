import SwiftUI

/// Starts a text conversation with the agent; a long press starts voice mode instead. While one is live and out
/// of sight, a small dot says so.
struct AgentLaunchButton: View {
    @ObservedObject var agent: AgentSession
    var width: CGFloat = 38
    var height: CGFloat = 36
    /// Asked on each tap; the floating button says no to the tap that ends a drag.
    var shouldLaunch: @MainActor () -> Bool = { true }

    @Environment(\.agentStartVoice) private var startVoice

    /// How long a press is held before it starts voice mode.
    static let voicePressDuration: Double = 0.5

    private static let orbDiameter: CGFloat = 22

    // Gestures rather than a Button: a Button's action also fires on the release that ends a long press.
    var body: some View {
        AgentMeteredOrb(meter: agent.meter, activity: agent.activity, diameter: Self.orbDiameter)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(Self.tapOrHold(
                onTap: launchText,
                onHold: {
                    guard shouldLaunch() else { return }
                    startVoice?()
                }
            ))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Agent")
            .accessibilityValue(phaseValue)
            .accessibilityHint(startVoice == nil ? "" : "Touch and hold to talk hands-free.")
            .accessibilityAction { launchText() }
            .accessibilityActions {
                if let startVoice {
                    Button("Start voice conversation") { startVoice() }
                }
            }
            .accessibilityIdentifier("agent.launch")
            // Outside the button's element, so it can be found on its own; at the orb's top trailing edge.
            .overlay(alignment: .topTrailing) {
                if isLiveAndHidden {
                    Circle()
                        .fill(AgentAccent.fill)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                        .frame(width: 8, height: 8)
                        .offset(x: 3 - (width - Self.orbDiameter) / 2, y: (height - Self.orbDiameter) / 2 - 3)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("agent.launch.live-dot")
                }
            }
    }

    /// A long press, or a tap when the press ends before it counts as long. The long press goes first: a tap
    /// tried first would take every press, since it has no time limit.
    static func tapOrHold(
        onTap: @escaping () -> Void,
        onHold: @escaping () -> Void
    ) -> some Gesture {
        LongPressGesture(minimumDuration: voicePressDuration)
            .onEnded { _ in onHold() }
            .exclusively(before: TapGesture().onEnded(onTap))
    }

    private func launchText() {
        guard shouldLaunch() else { return }
        Task { await agent.launch(mode: .text) }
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

/// The launch button in the terminal's toolbar, for the agent in the environment (`agentDockSession`), while
/// the agent's bar is swiped away during a conversation; a tap brings the bar back. Nothing otherwise, or with
/// no agent, as with the SDK's own widget.
struct AgentToolbarLaunchSlot: View {
    let width: CGFloat
    let height: CGFloat

    @Environment(\.agentDockSession) private var session

    var body: some View {
        if let session {
            AgentToolbarLaunchOrb(agent: session, width: width, height: height)
        }
    }
}

private struct AgentToolbarLaunchOrb: View {
    @ObservedObject var agent: AgentSession
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        if !AgentDockView.isShown(phase: agent.phase, presentation: agent.presentation) {
            AgentLaunchButton(agent: agent, width: width, height: height)
        }
    }
}
