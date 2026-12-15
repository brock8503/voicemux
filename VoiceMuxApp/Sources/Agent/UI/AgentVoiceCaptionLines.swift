import SwiftUI

/// The voice screen's caption: the agent's latest line (or that no agent is set up, with the way to set one up), then
/// what it heard. Short of height (on its side at the largest sizes) the agent's line keeps its lines and what it
/// heard goes; it kept its line there and cut the agent's to one (flex's pass over train118, 2026-12-14). Only at
/// the accessibility sizes: at the others both always show, as before.
struct AgentVoiceCaptionLines: View {
    let line: String?
    let setUp: AgentSetUpAction?
    let heard: String?

    @Environment(\.voicemuxAppTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .vertical) {
                    lines(heard: heard)
                    lines(heard: nil)
                }
            } else {
                lines(heard: heard)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func lines(heard: String?) -> some View {
        VStack(spacing: 14) {
            if let line {
                Text(line)
                    .font(VoiceMuxFont.font(.title2))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 8 : 6)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("agent.voice.caption")
            }
            // With no agent set up the caption says so; the way to set one up goes under it, as in the drawer.
            if let setUp { AgentVoiceSetUpButtons(setUp: setUp) }
            if let heard {
                Text("You: \u{201C}\(heard)\u{201D}")
                    .font(VoiceMuxFont.terminalInput)
                    .foregroundStyle(AgentCaptionInk.color(.secondary, on: .drawer, theme: theme))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .accessibilityIdentifier("agent.voice.heard")
            }
        }
    }
}
