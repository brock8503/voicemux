import SwiftUI

/// Says no agent is set up, with the way to set one up, at the top of the drawer.
struct AgentSetUpHint: View {
    let action: AgentSetUpAction
    /// A Send was just tried with no agent: the banner shows its text and border in the accent, and says so.
    let isPointedAt: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Text("Set up the agent to talk or type to it.")
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(isPointedAt ? VoiceMuxAccent.fill : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Agent Settings") { action.open() }
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .tint(VoiceMuxAccent.fill)
                .frame(minHeight: 44)
                .accessibilityValue(isPointedAt ? "Send needs the agent set up" : "")
                .accessibilityIdentifier("agent.setup.open")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(VoiceMuxAppPalette.rowSurface))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(VoiceMuxAccent.fill, lineWidth: 2)
                .opacity(isPointedAt ? 1 : 0)
        )
        .offset(x: isPointedAt && !reduceMotion ? 4 : 0)
        .animation(
            reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.18, dampingFraction: 0.25),
            value: isPointedAt
        )
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.setup")
    }
}

/// Says the microphone is off limits after voice mode couldn't start, with the way to allow it. The text
/// conversation it fell back to carries on below.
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

    private var banner: some View {
        HStack(spacing: 8) {
            Text(AgentAudioCoordinator.microphoneDeniedBanner)
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("agent.audio.banner")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .font(VoiceMuxFont.font(.caption, weight: .semibold))
            .accessibilityIdentifier("agent.audio.banner.settings")
            Button {
                audio.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("agent.audio.banner.dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(VoiceMuxAppPalette.rowSurface))
        .padding(.horizontal, 12)
    }
}
