import SwiftUI

// In landscape the agent's sheet has one height, as iOS gives sheets in compact height, so the swipe down that
// leaves the voice screen for the drawer in portrait bounces back. This button does it instead, keeping the call on.
extension AgentVoiceView {
    /// Whether the voice screen offers the button: only when short (a landscape phone) and with a drawer behind it.
    nonisolated static func showsConversationButton(isShort: Bool, isDrawerAvailable: Bool) -> Bool {
        isShort && isDrawerAvailable
    }

    /// Shows the conversation in the drawer, as the swipe down does in portrait; neutral, like the mute button.
    @ViewBuilder var showConversationButton: some View {
        if Self.showsConversationButton(isShort: verticalSizeClass == .compact, isDrawerAvailable: terminal.isShown) {
            roundButton(
                "chevron.down",
                label: "Show conversation",
                identifier: "agent.voice.conversation",
                fill: AnyShapeStyle(VoiceMuxAppPalette.rowIconSurface),
                foreground: AnyShapeStyle(VoiceMuxAppPalette.rowIconForeground),
                stroke: AnyShapeStyle(VoiceMuxAppPalette.separator)
            ) {
                session.presentation = .expanded
            }
            .accessibilityHint("Shows the conversation in the drawer. The call stays on.")
        }
    }
}
