import SwiftUI

/// The expanded agent: a header with the orb and connection state, chips for what the agent can see, the full
/// transcript, and a composer. Presented as a sheet whose medium detent leaves the terminal above it usable.
struct AgentDrawerView: View {
    @ObservedObject var session: AgentSession
    let context: AgentContextSnapshot
    let approvalCard: (AgentToolRecord) -> AnyView?

    init(
        session: AgentSession,
        context: AgentContextSnapshot,
        approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil }
    ) {
        self.session = session
        self.context = context
        self.approvalCard = approvalCard
    }

    var body: some View {
        VStack(spacing: 6) {
            header
            AgentContextChips(context: context)
            AgentTranscriptView(session: session, approvalCard: approvalCard)
            AgentComposerView(isEnabled: session.phase == .live) { text in
                Task { await session.send(text) }
            }
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RemuxAppPalette.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.drawer")
    }

    private var header: some View {
        HStack(spacing: 8) {
            AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: 22)
            Text("Remux agent")
                .font(RemuxFont.font(.footnote, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            statusPill
        }
        .padding(.horizontal, 12)
    }

    @Environment(\.remuxAppTheme) private var theme

    private var statusPill: some View {
        let (label, color) = connection
        return Text(label)
            .font(RemuxFont.font(.caption2))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(RemuxAppPalette.rowSurface))
            .accessibilityIdentifier("agent.drawer.status")
    }

    private var connection: (String, Color) {
        switch session.phase {
        case .live: ("● connected", (theme ?? .ghosttyDefault).paletteColor(2))
        case .connecting: ("connecting…", RemuxAccent.fill)
        case .idle, .ended, .failed: ("ended", RemuxAppPalette.sectionHeader.color(for: theme))
        }
    }
}

/// Presents `AgentDrawerView` while the agent is expanded. Pulling the sheet down returns the agent to the dock.
struct AgentDrawerPresenter: ViewModifier {
    @ObservedObject var session: AgentSession
    let context: AgentContextSnapshot
    let theme: TerminalTheme
    /// False while the drawer can't be shown (no terminal in front, or another sheet up).
    let isAvailable: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: isPresented) {
            AgentDrawerView(session: session, context: context)
                .remuxAppTheme(theme)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                .presentationBackground(RemuxAppPalette.background.color(for: theme))
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { isAvailable && session.presentation == .expanded },
            set: { presented in
                if !presented, session.presentation == .expanded { session.presentation = .docked }
            }
        )
    }
}

extension View {
    func agentDrawer(session: AgentSession, context: AgentContextSnapshot, theme: TerminalTheme, isAvailable: Bool) -> some View {
        modifier(AgentDrawerPresenter(session: session, context: context, theme: theme, isAvailable: isAvailable))
    }
}
