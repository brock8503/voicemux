import SwiftUI

/// Says no agent is set up, with the way to set one up, at the top of the drawer, as a warning Notice; or, when
/// its configuration couldn't be read, says that as an error Notice with Try Again.
struct AgentSetUpHint: View {
    let action: AgentSetUpAction
    /// A Send was just tried with no agent: the banner shows its text and border in the accent, and says so.
    let isPointedAt: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let title = "The agent isn’t set up"
    static let line = "Set it up to talk or type to it."
    static let unreadableTitle = "Couldn’t read the agent’s settings"
    static let unreadableLine = "They’re still saved on this iPhone. Try again in a moment."

    var body: some View {
        notice
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(VoiceMuxAccent.fill, lineWidth: 2)
                    .opacity(isPointedAt ? 1 : 0)
            )
            .offset(x: isPointedAt && !reduceMotion ? 4 : 0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.18, dampingFraction: 0.25),
                value: isPointedAt
            )
            .padding(.horizontal, 12)
            // The drawer opening is a moment the phone is most likely unlocked.
            .onAppear { if action.isUnreadable { action.tryReading() } }
    }

    private var pointedValue: String { isPointedAt ? "Send needs the agent set up" : "" }

    @ViewBuilder private var notice: some View {
        if action.isUnreadable {
            VoiceMuxNotice(
                severity: .error,
                systemImage: "person.badge.key",
                title: Self.unreadableTitle,
                line: Self.unreadableLine,
                actions: [
                    .init(title: ErrorCopy.tryAgain, identifier: "agent.setup.retry", value: pointedValue) {
                        action.tryReading()
                    },
                    .init(title: "Agent Settings", identifier: "agent.setup.open") { action.open() }
                ],
                identifier: "agent.setup"
            )
        } else {
            VoiceMuxNotice(
                severity: .warning,
                systemImage: "person.wave.2",
                title: Self.title,
                line: Self.line,
                actions: [.init(title: "Agent Settings", identifier: "agent.setup.open", value: pointedValue) {
                    action.open()
                }],
                identifier: "agent.setup"
            )
        }
    }
}

/// Says the microphone is off limits after voice mode couldn't start, with the way to allow it, as a warning
/// Notice. The text conversation it fell back to carries on below.
struct AgentMicrophoneDeniedBanner: View {
    @ObservedObject var audio: AgentAudioCoordinator
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            if isShown { banner.transition(AgentDrawerView.lineTransition) }
        }
        .animation(AgentDrawerView.lineAnimation, value: isShown)
    }

    private var isShown: Bool { audio.banner == AgentAudioCoordinator.microphoneDeniedBanner }

    static let title = "VoiceMux can’t use the microphone"
    static let line = "Allow it in Settings to talk to the agent. You can still type."

    private var banner: some View {
        VoiceMuxNotice(
            severity: .warning,
            systemImage: "mic.slash",
            title: Self.title,
            line: Self.line,
            actions: [.init(title: "Open Settings", identifier: "agent.audio.banner.settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }],
            onDismiss: { audio.dismissBanner() },
            identifier: "agent.audio.banner"
        )
        .padding(.horizontal, 12)
    }
}

extension View {
    /// A bare line over the drawer's transcript (the paused-for-a-call cue) on the banners' surface, so text scrolled
    /// under the floating top bar doesn't run through it, inset from the drawer's sides as the banners are.
    func agentDrawerLineSurface() -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(VoiceMuxAppPalette.rowSurface))
            .padding(.horizontal, 12)
    }
}
