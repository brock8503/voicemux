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
            AgentComposerView(text: $session.composerDraft, isEnabled: session.phase == .live) { text in
                Task { await session.send(text) }
            }
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RemuxAppPalette.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.drawer")
        // While the drawer is up, VoiceOver reads each of the agent's replies out once it is final; what was
        // said before the drawer came up isn't read again.
        .onAppear { announcedMessageIDs = AgentDrawerAnnouncements.finalMessageIDs(in: session.transcript) }
        .onChange(of: session.transcript) { _, transcript in
            for message in AgentDrawerAnnouncements.newFinalMessages(in: transcript, announced: announcedMessageIDs) {
                announcedMessageIDs.insert(message.id)
                AccessibilityNotification.Announcement(message.text).post()
            }
        }
    }

    @State private var announcedMessageIDs: Set<String> = []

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
        let (label, tone) = connection
        return Text(label)
            .font(RemuxFont.font(.caption2))
            .foregroundStyle(AgentCaptionInk.color(tone, on: .pill, theme: theme))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(RemuxAppPalette.rowSurface))
            .accessibilityIdentifier("agent.drawer.status")
    }

    private var connection: (String, AgentCaptionInk.Tone) {
        switch session.phase {
        case .live: ("● connected", .palette(2))
        case .connecting: ("connecting…", .accent)
        case .idle, .ended, .failed: ("ended", .secondary)
        }
    }
}

/// The agent's replies VoiceOver reads out while the drawer is up: each once, when it is final.
enum AgentDrawerAnnouncements {
    struct Message: Equatable {
        let id: String
        let text: String
    }

    static func finalMessageIDs(in transcript: [AgentTranscriptItem]) -> Set<String> {
        Set(finalMessages(in: transcript).map(\.id))
    }

    /// Final, non-empty agent messages in `transcript` not in `announced`, in order.
    static func newFinalMessages(in transcript: [AgentTranscriptItem], announced: Set<String>) -> [Message] {
        finalMessages(in: transcript).filter { !announced.contains($0.id) }
    }

    private static func finalMessages(in transcript: [AgentTranscriptItem]) -> [Message] {
        transcript.compactMap { item in
            guard case .agent(let id, let text, true) = item,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Message(id: id, text: text)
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
    let docking: AgentDrawerDocking
    let approvalCard: (AgentToolRecord) -> AnyView?

    func body(content: Content) -> some View {
        content.sheet(isPresented: isPresented, onDismiss: docking.drawerDismissed) {
            AgentDrawerView(session: session, context: context, approvalCard: approvalCard)
                .remuxAppTheme(theme)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                .presentationBackground(RemuxAppPalette.background.color(for: theme))
                .onAppear(perform: docking.drawerAppeared)
        }
        .onAppear { docking.session = session }
        .onChange(of: isAvailable, initial: true) { _, available in docking.isAvailable = available }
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

/// Keeps the drawer out of the way of other presentations and of the terminal's keyboard.
///
/// SwiftUI can't present a second sheet while the drawer's is up or still going, so whatever the terminal
/// presents goes through `presentAfterDocking`: the drawer docks first, and the presentation follows once the
/// drawer's sheet has gone. The agent stays docked afterwards, so the drawer doesn't come back when that
/// presentation closes.
///
/// The terminal follows `isDrawerPresented` to give up its keyboard while the drawer is up, which would
/// otherwise lift the drawer over it.
@MainActor final class AgentDrawerDocking: ObservableObject {
    weak var session: AgentSession?
    /// Whether the drawer's sheet is on screen, from its appearance until its dismissal completes.
    @Published private(set) var isDrawerPresented = false
    /// Whether the drawer can be shown at all, as its presenter last said.
    var isAvailable = false
    private var pending: [() -> Void] = []
    /// The one wait for the dismissal that the queued presentations share, from the first one queued until
    /// they run.
    private var timeoutTask: Task<Void, Never>?

    /// How long a presentation waits for the drawer's dismissal before going ahead anyway.
    let dismissalTimeout: Duration

    init(dismissalTimeout: Duration = .seconds(1)) {
        self.dismissalTimeout = dismissalTimeout
    }

    /// Whether the drawer is up or coming up: on screen, or expanded and available with its sheet still on
    /// the way, which a presentation must wait out as well.
    var isDrawerUp: Bool {
        isDrawerPresented || (isAvailable && session?.presentation == .expanded)
    }

    /// Docks the drawer when it is up.
    func dock() {
        guard let session, session.presentation == .expanded else { return }
        session.presentation = .docked
    }

    /// Runs `present` now when the drawer isn't up; otherwise docks it and runs `present` once it has gone.
    func presentAfterDocking(_ present: @escaping () -> Void) {
        guard isDrawerUp else {
            present()
            return
        }
        pending.append(present)
        dock()
        guard timeoutTask == nil else { return }
        timeoutTask = Task { @MainActor [weak self, dismissalTimeout] in
            try? await Task.sleep(for: dismissalTimeout)
            guard !Task.isCancelled else { return }
            self?.runPending()
        }
    }

    func drawerAppeared() {
        isDrawerPresented = true
    }

    func drawerDismissed() {
        isDrawerPresented = false
        // On the next turn, once UIKit has finished taking the sheet down.
        Task { @MainActor [weak self] in self?.runPending() }
    }

    private func runPending() {
        timeoutTask?.cancel()
        timeoutTask = nil
        let actions = pending
        pending = []
        actions.forEach { $0() }
    }
}

private struct AgentDrawerDockingKey: EnvironmentKey {
    static let defaultValue: AgentDrawerDocking? = nil
}

extension EnvironmentValues {
    /// Docks the agent drawer around the terminal's own presentations; nil where there is no drawer.
    var agentDrawerDocking: AgentDrawerDocking? {
        get { self[AgentDrawerDockingKey.self] }
        set { self[AgentDrawerDockingKey.self] = newValue }
    }
}

extension View {
    func agentDrawer(
        session: AgentSession,
        context: AgentContextSnapshot,
        theme: TerminalTheme,
        isAvailable: Bool,
        docking: AgentDrawerDocking,
        approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil }
    ) -> some View {
        modifier(AgentDrawerPresenter(
            session: session,
            context: context,
            theme: theme,
            isAvailable: isAvailable,
            docking: docking,
            approvalCard: approvalCard
        ))
        .environment(\.agentDrawerDocking, docking)
    }
}
