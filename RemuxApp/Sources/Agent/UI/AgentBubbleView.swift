import SwiftUI

/// One message in the expanded transcript: the user's on the right in the accent, the agent's on the left.
struct AgentBubbleView: View {
    let id: String
    let text: String
    let isUser: Bool
    /// The widest a bubble may grow, 82% of the transcript's width.
    let maxWidth: CGFloat

    static let widthFraction: CGFloat = 0.82

    var body: some View {
        HStack(spacing: 0) {
            if isUser { Spacer(minLength: 0) }
            Text(text)
                .font(RemuxFont.font(.footnote))
                .foregroundStyle(isUser ? AnyShapeStyle(RemuxAccent.onFill) : AnyShapeStyle(.primary))
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(bubbleShape.fill(isUser ? AnyShapeStyle(RemuxAccent.fill) : AnyShapeStyle(RemuxAppPalette.rowSurface)))
                .frame(maxWidth: maxWidth, alignment: isUser ? .trailing : .leading)
                .accessibilityLabel(Text(isUser ? "You: \(text)" : text))
                .accessibilityIdentifier("agent.bubble.\(id)")
            if !isUser { Spacer(minLength: 0) }
        }
    }

    /// Rounded, with the corner nearest the speaker's side tucked in.
    private var bubbleShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: 14,
            bottomLeadingRadius: isUser ? 14 : 4,
            bottomTrailingRadius: isUser ? 4 : 14,
            topTrailingRadius: 14,
            style: .continuous
        )
    }
}
