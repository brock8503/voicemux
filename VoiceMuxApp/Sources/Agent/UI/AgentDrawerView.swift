import Combine
import SwiftUI

/// The expanded agent: the orb in its toolbar, the full transcript, and a composer. Presented as a sheet whose medium detent leaves the terminal above it usable.
struct AgentDrawerView: View {
    @ObservedObject var session: AgentSession
    let approvalCard: (AgentToolRecord) -> AnyView?

    init(
        session: AgentSession,
        approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil }
    ) {
        self.session = session
        self.approvalCard = approvalCard
    }

    @Environment(\.agentStartVoice) private var startVoice
    /// What the agent does out of sight of the terminal, named at the drawer's top while it covers the dock.
    @Environment(\.agentOffscreenActivity) private var offscreenActivity
    @Environment(\.agentActivityJump) private var jump
    @Environment(\.agentSetUp) private var setUp

    /// The orb at the top trailing corner, then the content. A swipe down or the grabber docks it; VoiceOver's
    /// escape gesture does too. The orb sits in a plain row rather than a navigation bar: a toolbar on the
    /// medium detent's glass draws its items translucent, which washed the orb's bars out.
    var body: some View {
        drawerContent
    }

    private var drawerContent: some View {
        VStack(spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                voiceButton
            }
            .padding(.horizontal, TerminalSelectionSheetLayout.horizontalContentPadding - 8)
            .padding(.top, Self.orbRowTopPadding)
            if let audio = startVoice?.audio {
                // At the top, over the off-screen chip, while a call has paused the microphone.
                AgentPausedForCallReader(audio: audio) { isPaused in
                    VStack(spacing: 0) {
                        if isPaused {
                            AgentPausedForCallCue(
                                audio: audio, identifier: "agent.drawer.paused",
                                font: VoiceMuxFont.font(.footnote, weight: .semibold)
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .transition(Self.lineTransition)
                        }
                    }
                    .animation(Self.lineAnimation, value: isPaused)
                }
            }
            if let offscreenActivity {
                AgentActivityChip(activity: offscreenActivity) {
                    // Docked, so the terminal it goes to can be seen.
                    session.presentation = .docked
                    jump?(offscreenActivity)
                }
                .padding(.horizontal, 16)
                .transition(Self.lineTransition)
            }
            if let setUp {
                AgentSetUpHint(action: setUp, isPointedAt: sendPointedAtBanner)
            }
            if let audio = startVoice?.audio {
                AgentMicrophoneDeniedBanner(audio: audio)
            }
            AgentTranscriptView(session: session, approvalCard: approvalCard)
            // Why the conversation couldn't start or stopped, above the draft that waits for it. With no agent set
            // up, the banner at the top says so; this line never repeats it.
            if let status = shownStatus {
                Text(status)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("agent.drawer.status")
                    .transition(Self.lineTransition)
            }
            AgentComposerView(
                text: $session.composerDraft,
                focusRequest: $session.composerFocusRequested,
                isDictationBlocked: session.mode == .voice,
                onBlockedSend: setUp == nil ? nil : { _ in
                    // Nothing to send to: the draft stays as it is, and the banner points itself out.
                    pointAtBanner()
                    if let note = Self.missingAgentNote { AccessibilityNotification.Announcement(note).post() }
                }
            ) { text, dictated in
                Task { await session.sendStartingConversation(text, dictated: dictated) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Self.lineAnimation, value: offscreenActivity?.id)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.drawer")
        .accessibilityAction(.escape) { session.presentation = .docked }
        // While the drawer is up, VoiceOver reads each of the agent's replies out once it is final; what was
        // said before the drawer came up isn't read again.
        .onAppear { announcedMessageIDs = AgentDrawerAnnouncements.finalMessageIDs(in: session.transcript) }
        .onDisappear { pointTask?.cancel() }
        .onChange(of: setUp == nil) { _, configured in
            if configured { sendPointedAtBanner = false }
        }
        .animation(Self.lineAnimation, value: shownStatus)
        .onChange(of: session.transcript) { _, transcript in
            for message in AgentDrawerAnnouncements.newFinalMessages(in: transcript, announced: announcedMessageIDs) {
                announcedMessageIDs.insert(message.id)
                AccessibilityNotification.Announcement(message.text).post()
            }
        }
    }

    @State private var announcedMessageIDs: Set<String> = []
    /// Set for a moment after Send is tried with no agent set up, so the banner can point itself out.
    @State private var sendPointedAtBanner = false
    @State private var pointTask: Task<Void, Never>?

    /// About a second; under UI testing (debug builds only) long enough for a loaded Mac's slow queries to see it.
    static var pointDuration: Duration {
        #if DEBUG
        if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" { return .seconds(4) }
        #endif
        return .seconds(1)
    }

    private func pointAtBanner() {
        Haptic.warning()
        pointTask?.cancel()
        sendPointedAtBanner = true
        pointTask = Task {
            try? await Task.sleep(for: Self.pointDuration)
            guard !Task.isCancelled else { return }
            sendPointedAtBanner = false
        }
    }

    static let missingAgentNote = AgentConfigurationError.missingAgent.errorDescription

    /// The line over the draft: the conversation's failure, except a missing-agent one left from before the
    /// agent was set up. Never shown while the set-up banner is, which says it already.
    private var shownStatus: String? {
        if setUp != nil { return nil }
        let status = Self.status(session.phase)
        return status == Self.missingAgentNote ? nil : status
    }

    /// How a line over the transcript (the call cue, the off-screen chip, the microphone banner) comes and
    /// goes: it fades and slides, and what is below it moves with it instead of jumping.
    static let lineTransition: AnyTransition = .move(edge: .top).combined(with: .opacity)
    static let lineAnimation: Animation = .easeOut(duration: 0.2)

    static func voiceOrbDiameter(isCompact: Bool) -> CGFloat { AgentOrbButtonMetrics.diameter(isCompact: isCompact) }
    @ScreenIsCompact private var isCompactScreen
    /// Clears the sheet's grabber above the orb's button.
    static let orbRowTopPadding: CGFloat = 12

    /// The orb, as on the dock: it switches to voice mode, the drawer docking first and the voice screen
    /// following. VoiceOver hears the connection as its value.
    @ViewBuilder
    private var voiceButton: some View {
        if let startVoice {
            Button { startVoice() } label: {
                AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: Self.voiceOrbDiameter(isCompact: isCompactScreen))
                    .frame(width: AgentOrbButtonMetrics.target.width, height: AgentOrbButtonMetrics.target.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voice")
            .accessibilityValue(Self.connectionDescription(session.phase))
            .accessibilityHint("Talk to the agent hands-free.")
            .accessibilityIdentifier("agent.drawer.voice")
        }
    }

    /// The conversation's connection in words, for VoiceOver.
    /// The line over the composer: why the conversation failed, nil otherwise.
    static func status(_ phase: AgentPhase) -> String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    static func connectionDescription(_ phase: AgentPhase) -> String {
        switch phase {
        case .live: "connected"
        case .connecting: "connecting"
        case .idle, .ended, .failed: "ended"
        }
    }

}

/// Opens the agent's settings, from the drawer's set-up hint.
struct AgentSetUpAction {
    let open: @MainActor () -> Void
}

private struct AgentSetUpKey: EnvironmentKey {
    static let defaultValue: AgentSetUpAction? = nil
}

extension EnvironmentValues {
    /// Set while no agent is set up: the drawer then says so, with a button to the agent's settings.
    var agentSetUp: AgentSetUpAction? {
        get { self[AgentSetUpKey.self] }
        set { self[AgentSetUpKey.self] = newValue }
    }
}

/// Says no agent is set up, with the way to set one up, at the top of the drawer.
private struct AgentSetUpHint: View {
    let action: AgentSetUpAction
    /// A Send was just tried with no agent: the banner shows its text and border in the accent, and says so.
    let isPointedAt: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Text("Set up the agent to talk or type to it.")
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(isPointedAt ? VoiceMuxAccent.fill : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Agent Settings") { action.open() }
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .tint(VoiceMuxAccent.fill)
                .frame(minHeight: 44)
                .accessibilityValue(isPointedAt ? "Send needs the agent set up" : "")
                .accessibilityIdentifier("agent.setup.open")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(VoiceMuxAppPalette.rowSurface))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(VoiceMuxAccent.fill, lineWidth: 2)
                .opacity(isPointedAt ? 1 : 0)
        )
        .offset(x: isPointedAt && !reduceMotion ? 4 : 0)
        .animation(
            reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.18, dampingFraction: 0.25),
            value: isPointedAt
        )
        .padding(.horizontal, 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.setup")
    }
}

/// Says the microphone is off limits after voice mode couldn't start, with the way to allow it. The text
/// conversation it fell back to carries on below.
private struct AgentMicrophoneDeniedBanner: View {
    @ObservedObject var audio: AgentAudioCoordinator
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            if isShown { banner.transition(AgentDrawerView.lineTransition) }
        }
        .animation(AgentDrawerView.lineAnimation, value: isShown)
    }

    private var isShown: Bool { audio.banner == AgentAudioCoordinator.microphoneDeniedBanner }

    private var banner: some View {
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
    /// How visible the terminal's location row and the voice screen's copy of it are (`AgentSheetChromeFade`).
    var chromeFade = AgentSheetChromeFade.terminalOnly
}

/// What the agent's sheet shows at full height: the voice screen, and what it follows.
struct AgentSheetVoice {
    let audio: AgentAudioCoordinator
    let context: AgentContextSnapshot
    let approvals: AgentApprovalCoordinator?
    let terminal: AgentVoiceTerminal
    let activity: AgentActivityTracker
}

/// The agent's one sheet, with two heights: `AgentDrawerView` at `.medium` while the agent is expanded, and the
/// voice screen at `.large` while it is in voice. The height and `session.presentation` follow each other
/// through `AgentSheetDetents`: swiping voice down shows the drawer with the conversation still in voice,
/// dragging the drawer up starts voice as its orb does, and swiping the drawer down docks the agent. Where only
/// voice can show, the sheet has only its height, and swiping it down docks the agent.
struct AgentSheetPresenter: ViewModifier {
    @ObservedObject var session: AgentSession
    let theme: TerminalTheme
    /// False while the drawer can't be shown (no terminal or Home in front, or another sheet up).
    let isDrawerAvailable: Bool
    /// False while the voice screen can't be shown (another sheet of the shell's is up).
    let isVoiceAvailable: Bool
    @ObservedObject var docking: AgentDrawerDocking
    let voice: AgentSheetVoice
    let approvalCard: (AgentToolRecord) -> AnyView?

    @State private var edge = AgentDrawerEdge()
    @State private var detent: PresentationDetent = .medium
    /// Which of the two the sheet shows; kept while it goes, so the voice screen doesn't turn into the drawer
    /// as it slides away.
    @State private var shown: AgentPresentation = .expanded
    /// Whether the drawer's composer has the keyboard, which pins the sheet at the drawer's height.
    @State private var isComposerFocused = false
    /// A drag up is starting voice; another drag meanwhile starts nothing more.
    @State private var isStartingVoice = false

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: isPresented,
            onDismiss: {
                edge.top = nil; isComposerFocused = false; isTypingDragSettling = false; docking.sheetDismissed()
            }
        ) {
            sheetContent
                .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { top in
                    edge.top = top
                    followSheetTop(top)
                    followTypingDrag(top)
                }
                .onDisappear { edge.top = nil; edge.chromeFade = .terminalOnly }
                .onPreferenceChange(AgentComposerFocusKey.self) { isComposerFocused = $0 }
                .voicemuxAppTheme(theme)
                .presentationDetents(detents, selection: $detent)
                .onChange(of: detent) { _, detent in reach(detent) }
                .onChange(of: isComposerFocused) {
                    typingTop = isComposerFocused ? Self.typingTop(edge.top) : nil
                    followPresentation()
                }
                // The keyboard changing its height (the swipe-typing card going, a prediction row) moves the sheet
                // too: no drag; once it has, the sheet's top is where a drag is measured from.
                .onReceive(Self.keyboard(UIResponder.keyboardWillChangeFrameNotification)) { _ in
                    isKeyboardMoving = true
                }
                .onReceive(Self.keyboard(UIResponder.keyboardDidChangeFrameNotification)) { _ in
                    isKeyboardMoving = false
                    typingTop = isComposerFocused ? Self.typingTop(edge.top) : nil
                    waitForTypingDragRest()
                }
                .interactiveDismissDisabled(
                    AgentSheetDetents.holdsTypingDrawer && (isComposerFocused || isTypingDragSettling)
                )
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
                // The terminal's own sheets' background: Liquid Glass on iOS 26, a material before it. The voice
                // screen draws its own over it.
                .voicemuxSheetPresentationBackground()
                .ghosttyTerminalChromePresentation(theme)
                .onAppear(perform: docking.sheetAppeared)
        }
        .environment(edge)
        // Out here, so the sheet comes up at the height of what it shows.
        .onChange(of: session.presentation, initial: true) { followPresentation() }
        .onAppear { docking.session = session }
        .onChange(of: isDrawerAvailable, initial: true) { _, available in docking.isAvailable = available }
        .onChange(of: isVoiceAvailable, initial: true) { _, available in docking.isVoiceAvailable = available }
    }

    @ViewBuilder private var sheetContent: some View {
        if shown == .voice {
            AgentVoiceScreen(
                session: session, audio: voice.audio, context: voice.context, approvals: voice.approvals,
                terminal: voice.terminal, activity: voice.activity
            )
        } else {
            AgentDrawerView(session: session, approvalCard: approvalCard)
        }
    }

    /// The highest the sheet has been while showing voice: the voice screen's height.
    @State private var largeTop: CGFloat?

    /// Fades the two location rows by how far the sheet is from the voice screen's height toward the drawer's.
    /// The drawer has no copy of its own, so there only the terminal's fades, as the sheet is dragged up toward
    /// voice; the voice screen's copy shows once voice does.
    private func followSheetTop(_ top: CGFloat) {
        if shown == .voice, top < (largeTop ?? .infinity) { largeTop = top }
        edge.chromeFade = AgentSheetChromeFade(
            sheetTop: top, showsVoice: shown == .voice, largeTop: largeTop, screenHeight: UIScreen.main.bounds.height
        )
    }

    /// The highest the sheet's top has stood while the composer has had the keyboard; nil without it.
    @State private var typingTop: AgentSheetDetents.TypingTop?
    /// A drag that dropped the keyboard hasn't come to rest: the sheet doesn't close from it. The next drag can.
    @State private var isTypingDragSettling = false
    /// Ends `isTypingDragSettling` once the sheet has stood still for `AgentSheetDetents.typingDragRest`.
    @State private var typingDragRest: Task<Void, Never>?
    /// The keyboard is changing its frame, which moves the sheet with it.
    @State private var isKeyboardMoving = false

    private static func keyboard(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: name)
    }

    /// The sheet's top on the screen as it is turned now.
    private static func typingTop(_ top: CGFloat?) -> AgentSheetDetents.TypingTop? {
        top.map { AgentSheetDetents.TypingTop(top: $0, screen: UIScreen.main.bounds.size) }
    }

    /// Ends the hold of a drag that dropped the keyboard once the sheet has stood still, with the keyboard done
    /// moving, for `AgentSheetDetents.typingDragRest`: each move of the sheet or the keyboard starts the wait again,
    /// so neither the keyboard going nor the sheet passing the drawer's height on the way down ends it.
    private func waitForTypingDragRest() {
        typingDragRest?.cancel()
        guard isTypingDragSettling, !isKeyboardMoving else { return }
        typingDragRest = Task { @MainActor in
            try? await Task.sleep(for: AgentSheetDetents.typingDragRest)
            guard !Task.isCancelled else { return }
            isTypingDragSettling = false
        }
    }

    /// Drops the composer's keyboard once a drag pulls the typing drawer down (`AgentSheetDetents.follow`), where
    /// iOS doesn't itself (`AgentSheetDetents.holdsTypingDrawer`).
    private func followTypingDrag(_ top: CGFloat) {
        guard AgentSheetDetents.holdsTypingDrawer else { return }
        waitForTypingDragRest()
        guard isComposerFocused, !isKeyboardMoving else { return }
        let followed = AgentSheetDetents.follow(top: top, screen: UIScreen.main.bounds.size, typingTop: typingTop)
        typingTop = followed.typingTop
        if followed.dropsKeyboard {
            isTypingDragSettling = true
            waitForTypingDragRest()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    private var detents: Set<PresentationDetent> {
        AgentSheetDetents.detents(isDrawerAvailable: isDrawerAvailable, isComposerFocused: isComposerFocused)
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: {
                (isDrawerAvailable && session.presentation == .expanded)
                    || (isVoiceAvailable && session.presentation == .voice)
            },
            set: { presented in
                guard !presented, session.presentation == .expanded || session.presentation == .voice else { return }
                session.presentation = .docked
            }
        )
    }

    /// Moves the sheet to the height of the presentation, and shows what goes there. A height that already
    /// matches changes nothing, so this and `reach` settle in one pass.
    private func followPresentation() {
        let presentation = session.presentation
        guard let target = AgentSheetDetents.detent(for: presentation) else { return }
        shown = presentation
        if presentation != .voice {
            edge.chromeFade = .terminalOnly
        } else if let top = edge.top {
            // Voice can come up after the sheet has stopped moving (a drag up starts it, and it arrives later),
            // when no geometry change follows to fade the voice screen's row in: done here from where it stands.
            followSheetTop(top)
        } else {
            edge.chromeFade = .voice
        }
        if target != detent, detents.contains(target) { detent = target }
    }

    /// The sheet reached `detent`, by a drag or by `followPresentation`.
    private func reach(_ detent: PresentationDetent) {
        VoiceMuxLog.info(.ui, "sheet.detent", ["detent": detent == .large ? "large" : "medium"])
        let isLive = session.phase == .connecting || session.phase == .live
        switch AgentSheetDetents.change(
            to: detent, presentation: session.presentation, mode: session.mode ?? .text, isLive: isLive,
            isComposerFocused: isComposerFocused
        ) {
        case .none:
            break
        case .present(let presentation):
            session.presentation = presentation
        case .startVoice:
            guard !isStartingVoice else { return }
            isStartingVoice = true
            Task { @MainActor in
                await voice.audio.startVoice()
                isStartingVoice = false
                // Without the microphone the agent stays in the drawer, so the sheet goes back to its height.
                followPresentation()
            }
        }
    }
}

/// Whether the agent drawer's composer has the keyboard, for the sheet to keep the drawer's height.
struct AgentComposerFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Keeps the agent's sheet (the drawer, or the voice screen at full height) out of the way of other
/// presentations and of the terminal's keyboard.
///
/// SwiftUI can't present a second sheet while the agent's is up or still going, so whatever the terminal
/// presents goes through `presentAfterDocking`: the agent docks first, and the presentation follows once its
/// sheet has gone. The agent stays docked afterwards, so the sheet doesn't come back when that presentation
/// closes.
///
/// The terminal follows `isCoveringTerminal` to give up its keyboard while the sheet is up at either height;
/// the keyboard would otherwise lift the drawer over the terminal, or stay over the voice screen.
@MainActor final class AgentDrawerDocking: ObservableObject {
    weak var session: AgentSession?
    /// Whether the agent's sheet is on screen, at either height, from its appearance until its dismissal
    /// completes.
    @Published private(set) var isSheetPresented = false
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

    /// Whether the agent's sheet is up or coming up: on screen, or presented and available with the sheet still
    /// on the way, which a presentation must wait out as well.
    var isDrawerUp: Bool {
        isSheetPresented
            || (isAvailable && session?.presentation == .expanded)
            || (isVoiceAvailable && session?.presentation == .voice)
    }

    /// Whether the agent's sheet is on screen over the terminal, at either height.
    var isCoveringTerminal: AnyPublisher<Bool, Never> {
        $isSheetPresented.removeDuplicates().eraseToAnyPublisher()
    }

    /// Docks the drawer when it is up. The voice screen stays: the terminal taking the keyboard docks the
    /// drawer, and nothing the terminal does on its own should end voice mode.
    func dock() {
        guard let session, session.presentation == .expanded else { return }
        session.presentation = .docked
    }

    /// Runs `present` now when the agent's sheet isn't up; otherwise docks the agent and runs `present` once its
    /// sheet has gone.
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

    func sheetAppeared() {
        isSheetPresented = true
        PresentationLog.presentation("agent-sheet", isPresented: true)
    }

    func sheetDismissed() {
        isSheetPresented = false
        PresentationLog.presentation("agent-sheet", isPresented: false)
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

    /// Whether `presentation` may show: not held, and the agent's sheet not on screen.
    func isClear(_ presentation: Presentation) -> Bool {
        !held.contains(presentation) && !docking.isSheetPresented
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
    /// Presents the agent's sheet over this view: the drawer while the agent is expanded, the voice screen while
    /// it is in voice (`AgentSheetPresenter`).
    func agentSheet(
        session: AgentSession,
        theme: TerminalTheme,
        isDrawerAvailable: Bool,
        isVoiceAvailable: Bool,
        docking: AgentDrawerDocking,
        voice: AgentSheetVoice,
        approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil }
    ) -> some View {
        modifier(AgentSheetPresenter(
            session: session,
            theme: theme,
            isDrawerAvailable: isDrawerAvailable,
            isVoiceAvailable: isVoiceAvailable,
            docking: docking,
            voice: voice,
            approvalCard: approvalCard
        ))
        .environment(\.agentDrawerDocking, docking)
    }
}
