import SwiftUI

/// The agent's own toolbar while it has nothing to report: the composer to type to it and the orb to talk to it
/// (still, one of the accent circles, the size of the composer's send button),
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

    /// This toolbar's orb among `ToolbarPanelClearance.voiceOrbs`.
    @State private var orbID = UUID()

    static func orbDiameter(isCompact: Bool) -> CGFloat { AgentOrbButtonMetrics.diameter(isCompact: isCompact) }
    @ScreenIsCompact private var isCompactScreen
    /// The group's sizes are the terminal toolbar's composer and keyboard group's, compact where that is, so the
    /// two groups stacked at the trailing edge are one width.
    private var spacing: CGFloat { isCompactScreen ? 1 : 2 }
    private var padding: CGFloat { isCompactScreen ? 3 : 5 }
    private var buttonWidth: CGFloat {
        isCompactScreen ? GhosttyKeyboardChromeSizing.compactDockButtonWidth : GhosttyKeyboardChromeSizing.dockButtonWidth
    }

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            // Each button takes touches over the gap between them and the group's padding: 44 pt across.
            let insets = GhosttyKeyboardChromeSizing.touchInsets(
                widths: [buttonWidth, buttonWidth],
                spacing: spacing, edge: padding
            )
            HStack(spacing: 0) {
                GhosttyKeyboardChromeDockButton(
                    systemName: "square.and.pencil",
                    badge: nil,
                    width: buttonWidth,
                    height: GhosttyKeyboardChromeSizing.dockButtonHeight,
                    accessibilityLabel: "Ask VoiceMux",
                    accessibilityHint: "Type to the agent.",
                    accessibilityIdentifier: textIdentifier,
                    isEnabled: true,
                    verticalTouchPadding: GhosttyKeyboardChromeSizing.controlGroupVerticalPadding,
                    touchInsets: insets[0],
                    action: onText
                )
                Button { onVoice?() } label: {
                    AgentOrb(level: 0, activity: .listening, diameter: Self.orbDiameter(isCompact: isCompactScreen), isStill: true)
                        .frame(width: buttonWidth, height: GhosttyKeyboardChromeSizing.dockButtonHeight)
                        // The group's padding, which the buttons supply themselves so each takes touches over
                        // its full height.
                        .padding(.vertical, GhosttyKeyboardChromeSizing.controlGroupVerticalPadding)
                        .padding(.leading, insets[1].leading)
                        .padding(.trailing, insets[1].trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onVoice == nil)
                .accessibilityLabel("Voice")
                .accessibilityHint("Talk to the agent hands-free.")
                .accessibilityIdentifier(voiceIdentifier)
                // The orb draws over the toolbar's panels (the hist key's), which stand clear of it.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    ToolbarPanelClearance.voiceOrbs[orbID] = frame
                }
                .onDisappear { ToolbarPanelClearance.voiceOrbs[orbID] = nil }
            }
            .ghosttyTouchOverflow(GhosttyTouchInsets.overflow(insets, edge: padding))
            .ghosttyToolbarGroupSurface()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}
