import SwiftUI

/// The agent's own toolbar while it has nothing to report: the composer to type to it and the orb to talk to it
/// (still, one of the accent circles, the size of the composer's send button),
/// in a group like the terminal toolbar's composer and keyboard, on the trailing edge of its own row.
/// Where the dock folds into it during a conversation, the orb is the bar's, folded, and moves as the bar's did.
struct AgentIdleToolbar: View {
    @ObservedObject var session: AgentSession
    /// Whether the dock folded into this toolbar after a quiet spell (`AgentDockView`).
    var isFolded = false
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

    /// Whether the orb follows the session's meter, with the voice screen's, drawer's and bar's orbs: folded during
    /// an open conversation, voice or typed. Otherwise it stands still for the agent.
    static func orbFollowsMeter(phase: AgentPhase, isFolded: Bool) -> Bool {
        isFolded && (phase == .live || phase == .connecting)
    }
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
                // A group slot (its key and the gap's halves), over the toolbar's compose key below; drawn over its
                // neighbours' edges so it takes touches 44 pt across.
                AgentStopButton(
                    session: session, identifier: voiceIdentifier.replacingOccurrences(of: ".voice", with: ".stop"),
                    width: buttonWidth + spacing,
                    height: GhosttyKeyboardChromeSizing.baselineHeight
                )
                .contentShape(Rectangle().inset(by: min(0, (buttonWidth + spacing - 44) / 2)))
                .zIndex(1)
                Button { onVoice?() } label: {
                    orb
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

    @ViewBuilder
    private var orb: some View {
        let diameter = Self.orbDiameter(isCompact: isCompactScreen)
        if Self.orbFollowsMeter(phase: session.phase, isFolded: isFolded) {
            AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: diameter)
        } else {
            AgentOrb(level: 0, activity: .listening, diameter: diameter, isStill: true)
        }
    }
}
