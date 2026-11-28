import SwiftUI

/// Marks the pane the agent is typing into (`type_text`, `send_keys`), at its top leading corner, for as
/// long as the call is listed: a long paste keeps it up from its first chunk to its last.
struct AgentTypingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "keyboard")
                .imageScale(.small)
            dots
        }
        .font(VoiceMuxFont.font(.caption2, weight: .medium))
        .foregroundStyle(AgentAccent.onFill)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule(style: .continuous).fill(AgentAccent.fill))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement()
        .accessibilityLabel(Text("Agent is typing"))
        .accessibilityIdentifier("agent.typing-indicator")
    }

    /// Three dots that rise in turn; still under Reduce Motion.
    @ViewBuilder
    private var dots: some View {
        if reduceMotion || AgentUITestMotion.holdsStill {
            Text("•••")
        } else {
            TimelineView(.periodic(from: .now, by: 0.2)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate / 0.2) % 3
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { dot in
                        Circle()
                            .frame(width: 3.5, height: 3.5)
                            .opacity(dot == step ? 1 : 0.45)
                            .offset(y: dot == step ? -1.5 : 0)
                    }
                }
                .animation(.easeInOut(duration: 0.18), value: step)
            }
        }
    }
}
