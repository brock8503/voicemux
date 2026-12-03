import Combine
import SwiftUI

/// The expanded agent: a header with the orb and connection state, chips for what the agent can see, the full
/// transcript, and a composer. Presented as a sheet whose medium detent leaves the terminal above it usable.
struct AgentDrawerView: View {
    @ObservedObject var session: AgentSession
    let context: AgentContextSnapshot
    let approvalCard: (AgentToolRecord) -> AnyView?
    /// Owns whether the agent may type and run commands without asking (`policy.typeFreely`), for this
    /// conversation; nil hides the switch.
    let typeFreely: VoiceMuxToolRouter?

    static let typeFreelyTitle = "Let the agent type freely"
    static let typeFreelyHelp =
        "The agent can type and run commands in the terminal without asking. It still asks before closing or ending anything."

    init(
        session: AgentSession,
        context: AgentContextSnapshot,
        approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil },
        typeFreely: VoiceMuxToolRouter? = nil
    ) {
        self.session = session
        self.context = context
        self.approvalCard = approvalCard
        self.typeFreely = typeFreely
    }

    @Environment(\.agentStartVoice) private var startVoice
    /// What the agent does out of sight of the terminal, named under the header while the drawer covers the dock.
    @Environment(\.agentOffscreenActivity) private var offscreenActivity
    @Environment(\.agentActivityJump) private var jump

    /// Laid out as the terminal's Panes and Tabs sheets are: an inline title with a close button and the
    /// sheet's actions in the navigation bar, a context line under it, then the content.
    var body: some View {
        NavigationStack {
            drawerContent
                .navigationTitle("VoiceMux agent")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            Haptic.tap()
                            session.presentation = .docked
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close agent")
                        .accessibilityIdentifier("agent.drawer.close")
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        voiceButton
                        menu
                    }
                }
        }
    }

    private var drawerContent: some View {
        VStack(spacing: 6) {
            header
            if let audio = startVoice?.audio {
                // Under the header, over the off-screen chip, while a call has paused the microphone.
                AgentPausedForCallReader(audio: audio) { isPaused in
                    if isPaused {
                        AgentPausedForCallCue(
                            audio: audio, identifier: "agent.drawer.paused",
                            font: VoiceMuxFont.font(.footnote, weight: .semibold)
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                    }
                }
            }
            if let offscreenActivity {
                AgentActivityChip(activity: offscreenActivity) {
                    // Docked, so the terminal it goes to can be seen.
                    session.presentation = .docked
                    jump?(offscreenActivity)
                }
                .padding(.horizontal, 16)
            }
            if let audio = startVoice?.audio {
                AgentMicrophoneDeniedBanner(audio: audio)
            }
            AgentContextChips(context: context)
            AgentTranscriptView(session: session, approvalCard: approvalCard)
            AgentComposerView(
                text: $session.composerDraft, isEnabled: AgentComposerView.isEnabled(phase: session.phase),
                focusRequest: $session.composerFocusRequested,
                isDictationBlocked: session.mode == .voice
            ) { text in
                Task { await session.send(text) }
            }
        }
        .padding(.top, TerminalSelectionSheetLayout.navigationToContextSpacing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    /// The context line under the title: the orb and the connection.
    private var header: some View {
        HStack(spacing: 8) {
            AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: 20)
            statusPill
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TerminalSelectionSheetLayout.horizontalContentPadding)
    }

    static let voiceOrbDiameter: CGFloat = 28

    /// The orb, as on the dock: it switches to voice mode, the drawer docking first and the voice screen
    /// following. VoiceOver hears the connection as its value.
    @ViewBuilder
    private var voiceButton: some View {
        if let startVoice {
            Button { startVoice() } label: {
                AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: Self.voiceOrbDiameter)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voice")
            .accessibilityValue(Self.connectionDescription(session.phase))
            .accessibilityHint("Talk to the agent hands-free.")
            .accessibilityIdentifier("agent.drawer.voice")
        }
    }

    /// The conversation's connection in words, for VoiceOver.
    static func connectionDescription(_ phase: AgentPhase) -> String {
        switch phase {
        case .live: "connected"
        case .connecting: "connecting"
        case .idle, .ended, .failed: "ended"
        }
    }

    @ViewBuilder
    private var menu: some View {
        if let typeFreely {
            AgentDrawerMenu(router: typeFreely, isConversationOpen: isConversationOpen)
        }
    }

    private var isConversationOpen: Bool {
        session.phase == .live || session.phase == .connecting
    }

    @Environment(\.voicemuxAppTheme) private var theme

    private var statusPill: some View {
        let (label, tone) = connection
        return Text(label)
            .font(VoiceMuxFont.font(.caption, weight: .medium))
            .foregroundStyle(AgentCaptionInk.color(tone, on: .pill, theme: theme))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(VoiceMuxAppPalette.rowSurface))
            .overlay(Capsule(style: .continuous).strokeBorder(
                Color(uiColor: AgentCaptionInk.uiColor(tone, on: .pill, theme: theme)).opacity(0.35), lineWidth: 1
            ))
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

/// Says the microphone is off limits after voice mode couldn't start, with the way to allow it. The text
/// conversation it fell back to carries on below.
private struct AgentMicrophoneDeniedBanner: View {
    @ObservedObject var audio: AgentAudioCoordinator
    @Environment(\.openURL) private var openURL

    var body: some View {
        if audio.banner == AgentAudioCoordinator.microphoneDeniedBanner {
            HStack(spacing: 8) {
                Text(AgentAudioCoordinator.microphoneDeniedBanner)
                    .font(VoiceMuxFont.font(.caption))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("agent.audio.banner")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .accessibilityIdentifier("agent.audio.banner.settings")
                Button {
                    audio.dismissBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("agent.audio.banner.dismiss")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(VoiceMuxAppPalette.rowSurface))
            .padding(.horizontal, 12)
        }
    }
}

/// The drawer header's menu: "Let the agent type freely", bound to the router's policy, which it observes so
/// the switch follows the reset when the conversation ends.
private struct AgentDrawerMenu: View {
    @ObservedObject var router: VoiceMuxToolRouter
    let isConversationOpen: Bool

    var body: some View {
        Menu {
            // Only for the conversation on: the switch resets when it ends, so it can't carry into the next.
            Toggle(isOn: $router.policy.typeFreely) {
                Text(AgentDrawerView.typeFreelyTitle)
                Text(AgentDrawerView.typeFreelyHelp)
            }
            .disabled(!isConversationOpen)
            .accessibilityHint(AgentDrawerView.typeFreelyHelp)
            .accessibilityIdentifier("agent.drawer.type-freely")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Agent options")
        .accessibilityIdentifier("agent.drawer.menu")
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

/// Where the drawer's sheet starts on screen, in global coordinates, while it is up: the terminal's outlines
/// stop there, so none runs on under the sheet and peeks out past its rounded corners.
@MainActor @Observable final class AgentDrawerEdge {
    var top: CGFloat?
}

/// Presents `AgentDrawerView` while the agent is expanded. Pulling the sheet down returns the agent to the dock.
/// The sheet waits for the voice screen's cover to go, so the keyboard button there never races the two.
struct AgentDrawerPresenter: ViewModifier {
    @ObservedObject var session: AgentSession
    let context: AgentContextSnapshot
    let theme: TerminalTheme
    /// False while the drawer can't be shown (no terminal in front, or another sheet up).
    let isAvailable: Bool
    @ObservedObject var docking: AgentDrawerDocking
    let approvalCard: (AgentToolRecord) -> AnyView?
    let typeFreely: VoiceMuxToolRouter?

    @State private var edge = AgentDrawerEdge()

    func body(content: Content) -> some View {
        content.sheet(isPresented: isPresented, onDismiss: { edge.top = nil; docking.drawerDismissed() }) {
            AgentDrawerView(session: session, context: context, approvalCard: approvalCard, typeFreely: typeFreely)
                .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { edge.top = $0 }
                .onDisappear { edge.top = nil }
                .voicemuxAppTheme(theme)
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                // The terminal's own sheets' background: Liquid Glass on iOS 26, a material before it.
                .voicemuxSheetPresentationBackground()
                .ghosttyTerminalChromePresentation(theme)
                .onAppear(perform: docking.drawerAppeared)
        }
        .environment(edge)
        .onAppear { docking.session = session }
        .onChange(of: isAvailable, initial: true) { _, available in docking.isAvailable = available }
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { isAvailable && session.presentation == .expanded && !docking.isVoicePresented },
            set: { presented in
                if !presented, session.presentation == .expanded { session.presentation = .docked }
            }
        )
    }
}

/// Keeps the drawer, and the voice screen, out of the way of other presentations and of the terminal's keyboard.
///
/// SwiftUI can't present a second sheet while the drawer's is up or still going, so whatever the terminal
/// presents goes through `presentAfterDocking`: the drawer docks first, and the presentation follows once the
/// drawer's sheet has gone. The agent stays docked afterwards, so the drawer doesn't come back when that
/// presentation closes. The voice screen's full-screen cover is treated the same way.
///
/// The terminal follows `isCoveringTerminal` to give up its keyboard while the drawer or the voice screen is
/// up; the keyboard would otherwise lift the drawer over the terminal, or stay over the voice screen.
@MainActor final class AgentDrawerDocking: ObservableObject {
    weak var session: AgentSession?
    /// Whether the drawer's sheet is on screen, from its appearance until its dismissal completes.
    @Published private(set) var isDrawerPresented = false
    /// Whether the voice screen's cover is on screen, from its appearance until its dismissal completes.
    @Published private(set) var isVoicePresented = false
    /// Whether the drawer can be shown at all, as its presenter last said.
    var isAvailable = false
    /// Whether the voice screen can be shown at all, as its presenter last said.
    var isVoiceAvailable = false
    private var pending: [() -> Void] = []
    /// The one wait for the dismissal that the queued presentations share, from the first one queued until
    /// they run.
    private var timeoutTask: Task<Void, Never>?

    /// How long a presentation waits for the drawer's dismissal before going ahead anyway.
    let dismissalTimeout: Duration

    init(dismissalTimeout: Duration = .seconds(1)) {
        self.dismissalTimeout = dismissalTimeout
    }

    /// Whether the drawer or the voice screen is up or coming up: on screen, or presented and available with
    /// its sheet or cover still on the way, which a presentation must wait out as well.
    var isDrawerUp: Bool {
        isDrawerPresented || isVoicePresented
            || (isAvailable && session?.presentation == .expanded)
            || (isVoiceAvailable && session?.presentation == .voice)
    }

    /// Whether the drawer or the voice screen is on screen over the terminal.
    var isCoveringTerminal: AnyPublisher<Bool, Never> {
        $isDrawerPresented.combineLatest($isVoicePresented)
            .map { $0 || $1 }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Docks the drawer when it is up. The voice screen stays: the terminal taking the keyboard docks the
    /// drawer, and nothing the terminal does on its own should end voice mode.
    func dock() {
        guard let session, session.presentation == .expanded else { return }
        session.presentation = .docked
    }

    /// Runs `present` now when neither the drawer nor the voice screen is up; otherwise docks the agent and
    /// runs `present` once its sheet or cover has gone.
    func presentAfterDocking(_ present: @escaping () -> Void) {
        guard isDrawerUp else {
            present()
            return
        }
        pending.append(present)
        dock()
        if let session, session.presentation == .voice { session.presentation = .docked }
        guard timeoutTask == nil else { return }
        timeoutTask = Task { @MainActor [weak self, dismissalTimeout] in
            try? await Task.sleep(for: dismissalTimeout)
            guard !Task.isCancelled else { return }
            self?.runPending()
        }
    }

    /// How many presentations wait for the drawer to go.
    var queuedCount: Int { pending.count }

    func drawerAppeared() {
        isDrawerPresented = true
    }

    func drawerDismissed() {
        isDrawerPresented = false
        // On the next turn, once UIKit has finished taking the sheet down.
        Task { @MainActor [weak self] in self?.runPending() }
    }

    func voiceAppeared() {
        isVoicePresented = true
    }

    func voiceDismissed() {
        isVoicePresented = false
        // On the next turn, once UIKit has finished taking the cover down.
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

/// Presentations of the shell's own (alerts it shows from far out, past the drawer's sheet) held back while
/// the agent drawer is up.
///
/// SwiftUI can't present from the shell while the drawer's sheet, presented further in, is up. `hold` docks the
/// drawer and holds the presentation until the drawer's sheet has gone (or `docking`'s timeout passes), and
/// `isClear` gates the presentation: not held, and the drawer's sheet not on screen. Whether the drawer is up is
/// read when `hold` is called. Observing the holds observes `docking` too.
@MainActor final class AgentDrawerHeldPresentations<Presentation: Hashable>: ObservableObject {
    @Published private(set) var held: Set<Presentation> = []
    let docking: AgentDrawerDocking
    private var dockingObservation: AnyCancellable?

    init(docking: AgentDrawerDocking) {
        self.docking = docking
        dockingObservation = docking.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func isHeld(_ presentation: Presentation) -> Bool {
        held.contains(presentation)
    }

    /// Holds `presentation` back until the drawer docks and goes; does nothing while the drawer isn't up or
    /// `presentation` is already held.
    func hold(_ presentation: Presentation) {
        guard docking.isDrawerUp, !held.contains(presentation) else { return }
        held.insert(presentation)
        docking.presentAfterDocking { [weak self] in self?.held.remove(presentation) }
    }

    /// Lets go of `presentation`, whose reason to show went away while it was held.
    func withdraw(_ presentation: Presentation) {
        held.remove(presentation)
    }

    /// Whether `presentation` may show: not held, and neither the drawer's sheet nor the voice screen's cover
    /// on screen.
    func isClear(_ presentation: Presentation) -> Bool {
        !held.contains(presentation) && !docking.isDrawerPresented && !docking.isVoicePresented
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
        approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil },
        typeFreely: VoiceMuxToolRouter? = nil
    ) -> some View {
        modifier(AgentDrawerPresenter(
            session: session,
            context: context,
            theme: theme,
            isAvailable: isAvailable,
            docking: docking,
            approvalCard: approvalCard,
            typeFreely: typeFreely
        ))
        .environment(\.agentDrawerDocking, docking)
    }
}
