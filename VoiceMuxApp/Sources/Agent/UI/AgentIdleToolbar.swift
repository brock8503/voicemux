import SwiftUI

/// The agent's own toolbar while it has nothing to report: the composer to type to it and the orb to talk to it
/// (still, the size of the composer's send button),
/// in a group like the terminal toolbar's composer and keyboard, on the trailing edge of its own row.
struct AgentIdleToolbar: View {
    @ObservedObject var session: AgentSession
    /// The row's identifier, and its buttons' (`textIdentifier`, `voiceIdentifier`).
    let identifier: String
    let textIdentifier: String
    let voiceIdentifier: String
    let onText: () -> Void
    /// Nil leaves the orb disabled.
    let onVoice: (() -> Void)?

    /// The composer's send button's size.
    static let orbDiameter: CGFloat = 34

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                GhosttyKeyboardChromeDockButton(
                    systemName: "square.and.pencil",
                    badge: nil,
                    width: GhosttyKeyboardChromeSizing.dockButtonWidth,
                    height: GhosttyKeyboardChromeSizing.dockButtonHeight,
                    accessibilityLabel: "Ask VoiceMux",
                    accessibilityHint: "Type to the agent.",
                    accessibilityIdentifier: textIdentifier,
                    isEnabled: true,
                    verticalTouchPadding: GhosttyKeyboardChromeSizing.controlGroupVerticalPadding,
                    action: onText
                )
                Button { onVoice?() } label: {
                    AgentOrb(level: 0, activity: .listening, diameter: Self.orbDiameter, isStill: true)
                        .frame(width: GhosttyKeyboardChromeSizing.dockButtonWidth, height: GhosttyKeyboardChromeSizing.dockButtonHeight)
                        // The group's padding, which the buttons supply themselves so each takes touches over
                        // its full height.
                        .padding(.vertical, GhosttyKeyboardChromeSizing.controlGroupVerticalPadding)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onVoice == nil)
                .accessibilityLabel("Voice")
                .accessibilityHint("Talk to the agent hands-free.")
                .accessibilityIdentifier(voiceIdentifier)
            }
            .padding(.horizontal, 5)
            .ghosttyToolbarGroupSurface()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}
