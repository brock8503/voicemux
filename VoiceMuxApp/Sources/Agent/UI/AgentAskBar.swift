import SwiftUI

/// Home's way to the agent before any session is open: "Ask VoiceMux…" with the orb on its trailing edge. Tapping
/// the text starts a text conversation (or carries on the one going) in the drawer, with the composer taking
/// the keyboard; the orb starts voice mode. It is what the drawer collapses to on Home, where there is no dock,
/// and while the agent opens a session from here the call's card sits above it.
struct AgentAskBar: View {
    @ObservedObject var session: AgentSession
    /// Starts voice mode (`AgentAudioCoordinator.startVoice()`, once the drawer has docked); nil hides the orb's
    /// voice action.
    let startVoice: AgentStartVoiceAction?

    static let placeholder = "Ask VoiceMux\u{2026}"
    static let height: CGFloat = 52
    static let orbDiameter: CGFloat = 34

    var body: some View {
        VStack(spacing: 6) {
            if let record = openingRecord {
                VStack { AgentToolCardView(record: record) }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("agent.ask-bar.tool")
            }
            bar
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        // Hidden under the drawer and the voice screen, which stand in for it, yet still laid out.
        .opacity(isCovered ? 0 : 1)
        .allowsHitTesting(!isCovered)
        .accessibilityHidden(isCovered)
        .animation(.easeOut(duration: 0.15), value: isCovered)
    }

    private var isCovered: Bool {
        session.presentation == .expanded || session.presentation == .voice
    }

    /// The `open_session` call running while the drawer is collapsed to the bar.
    private var openingRecord: AgentToolRecord? {
        guard session.presentation != .expanded else { return nil }
        return AgentHomeHighlight.runningRecord(in: session.transcript)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Button(action: openText) {
                Text(Self.placeholder)
                    .font(VoiceMuxFont.body)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ask VoiceMux")
            .accessibilityHint("Type to the agent.")
            .accessibilityIdentifier("agent.ask-bar.field")
            voiceButton
        }
        .frame(height: Self.height)
        .ghosttyChromeGlass(in: Capsule(style: .continuous), isInteractive: false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.ask-bar")
    }

    private var voiceButton: some View {
        Button {
            startVoice?()
        } label: {
            // The 52 pt square keeps the orb 9 pt in from the bar's ends, and the tap target full height.
            AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: Self.orbDiameter)
                .frame(width: Self.height, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(startVoice == nil)
        .accessibilityLabel("Voice")
        .accessibilityHint("Talk to the agent hands-free.")
        .accessibilityIdentifier("agent.ask-bar.voice")
    }

    /// Opens the drawer with the composer taking the keyboard: on the conversation going, whichever mode it is
    /// in, or a new text one.
    private func openText() {
        session.composerFocusRequested = true
        if session.phase == .live || session.phase == .connecting {
            session.presentation = .expanded
            return
        }
        Task { await session.launch(mode: .text, presentation: .expanded) }
    }
}
