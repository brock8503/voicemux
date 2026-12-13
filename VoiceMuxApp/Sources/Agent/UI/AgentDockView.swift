import SwiftUI

/// The slim agent bar above the terminal's toolbar keys: the orb, what the agent is doing or last said, and the
/// microphone. A tap or a swipe up expands it; a swipe down puts it away without ending the conversation.
///
/// The bar keeps its place while the agent is expanded, hidden under the drawer (`AgentDrawerView`), so the
/// terminal doesn't resize when the drawer opens or closes.
///
/// Every open terminal has the bar in its own bottom chrome, so each reserves its height and resizes once when
/// the bar comes or goes, the ones behind the front terminal included.
struct AgentDockView: View {
    @ObservedObject var session: AgentSession
    let approvals: AgentDockSummary.Approvals

    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverEnabled
    @Environment(\.voicemuxAppTheme) private var theme
    @Environment(\.agentStartVoice) private var startVoice
    @Environment(\.agentAudio) private var audio
    @Environment(\.agentCheckIn) private var checkIn
    /// What the agent does out of sight of the terminal, named in place of the caption, and how to go there.
    @Environment(\.agentOffscreenActivity) private var offscreenActivity
    @Environment(\.agentActivityJump) private var jump
    @Environment(\.agentActions) private var actions

    /// The bar's height including its vertical margins.
    static let height: CGFloat = 68
    static let verticalMargin: CGFloat = 8
    /// How far a drag must travel up or down before it expands or hides the bar.
    static let dragThreshold: CGFloat = 24
    /// The status bar's height: the toolbar's own (`GhosttyKeyboardChromeSizing.baselineHeight`).
    static let barHeight = GhosttyKeyboardChromeSizing.baselineHeight
    /// How long the bar stays quiet before it folds back into the small toolbar.
    static let collapseDelay: Duration = .seconds(15)

    /// Set once the agent has been quiet for `collapseDelay`; cleared by its next line or its next call.
    @State private var isCollapsed = false

    /// What the bar is showing, as far as folding goes: the agent's line, and whether it is quiet. Quiet means no
    /// call running or waiting for approval and no work named off screen, so a slow call doesn't fold the bar
    /// away mid-turn, and the quiet time is counted from when the work stops. Only this conversation's calls
    /// count, after the last divider: one carried over from a text conversation keeps the status it had, and
    /// its answer never comes.
    struct FoldKey: Equatable {
        let line: String
        let mayFold: Bool

        init(
            line: String, transcript: [AgentTranscriptItem], offscreen: AgentOffscreenActivity?, standby: Bool = false
        ) {
            self.line = line
            let start = transcript.lastIndex { if case .divider = $0 { true } else { false } }.map { $0 + 1 } ?? 0
            let isWorking = transcript[start...].contains { item in
                guard case .tool(let record) = item else { return false }
                return record.status == .running || record.status == .awaitingApproval
            }
            mayFold = !isWorking && offscreen == nil && !standby
        }
    }

    init(session: AgentSession, approvals: AgentDockSummary.Approvals = AgentDockSummary.Approvals()) {
        self.session = session
        self.approvals = approvals
    }

    /// Whether the bar is on screen: always, as Home's ask bar is, except once swiped away during a
    /// conversation (`.hidden`), when the toolbar's orb stands in for it until the conversation is over.
    /// Under the voice screen it goes, as the screen covers it.
    static func isShown(phase: AgentPhase, presentation: AgentPresentation) -> Bool {
        guard phase == .live || phase == .connecting else { return true }
        return presentation != .hidden && presentation != .voice
    }

    /// Whether the bar waits for a conversation, with its placeholder: none has started, or the last one's end
    /// line has gone.
    static func showsPlaceholder(phase: AgentPhase, presentation: AgentPresentation) -> Bool {
        guard phase != .live, phase != .connecting else { return false }
        return phase == .idle || presentation == .hidden
    }

    static let placeholder = GhosttyComposeBar.placeholder
    static func orbDiameter(isCompact: Bool) -> CGFloat { AgentOrbButtonMetrics.diameter(isCompact: isCompact) }
    @ScreenIsCompact private var isCompactScreen

    /// Whether the bar draws: not while the drawer is up over it.
    static func isVisible(presentation: AgentPresentation) -> Bool {
        presentation != .expanded
    }

    private var summary: AgentDockSummary {
        AgentDockSummary.make(
            phase: session.phase, activity: session.activity, transcript: session.transcript, approvals: approvals,
            actions: actions, isUnanswered: session.replyWatchdog.unanswered != nil
        )
    }

    var body: some View {
        let summary = summary
        let foldKey = FoldKey(line: summary.line, transcript: session.transcript, offscreen: offscreenActivity,
                              standby: checkIn?.isStandingBy == true)
        AgentPausedForCallReader(audio: audio) { isPaused in
            let captionLine = AgentDockCaptionLine.make(
                isPausedForCall: isPaused, offscreen: offscreenActivity, caption: summary.caption
            )
            Group {
                if Self.showsPlaceholder(phase: session.phase, presentation: session.presentation) {
                    // With nothing to report, the agent's own small toolbar, whose two buttons stand on their own.
                    idleToolbar(summary)
                } else if isCollapsed {
                    // Quiet for a while: folded back into the small toolbar, whose composer opens the drawer.
                    collapsedToolbar(summary)
                        .transition(.scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
                } else {
                    accessible(statusBar(summary, captionLine: captionLine), line: summary.line, captionLine: captionLine)
                        .transition(.scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
                }
            }
            .task(id: foldKey) {
                if isCollapsed { withAnimation(.spring(duration: 0.35)) { isCollapsed = false } }
                guard foldKey.mayFold else { return }
                try? await Task.sleep(for: Self.collapseDelay)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.45)) { isCollapsed = true }
            }
        }
        // Hidden under the drawer, which stands in for it, yet still laid out, so the terminal keeps its size.
        .opacity(Self.isVisible(presentation: session.presentation) ? 1 : 0)
        .allowsHitTesting(Self.isVisible(presentation: session.presentation))
        .accessibilityHidden(!Self.isVisible(presentation: session.presentation))
        .animation(.easeOut(duration: 0.15), value: session.presentation)
        // The drawer is a non-modal sheet, so VoiceOver could reach the bar behind it otherwise.
        .modifier(HiddenWhile(isHidden: !Self.isVisible(presentation: session.presentation)))
    }

    private func idleToolbar(_ summary: AgentDockSummary) -> some View {
        AgentIdleToolbar(
            session: session,
            // The composer button is the bar the dock was before, so it keeps the dock's identifier.
            identifier: "agent.dock.placeholder", textIdentifier: "agent.dock", voiceIdentifier: "agent.dock.voice",
            onText: { activate(summary) },
            onVoice: startVoice.map { voice in { voice() } }
        )
        .padding(.vertical, Self.verticalMargin)
        .frame(height: Self.height)
    }

    private func collapsedToolbar(_ summary: AgentDockSummary) -> some View {
        AgentIdleToolbar(
            session: session, isFolded: true,
            identifier: "agent.dock.collapsed", textIdentifier: "agent.dock", voiceIdentifier: "agent.dock.voice",
            onText: { activate(summary) },
            onVoice: {
                if isConversationOpen, session.mode == .voice { session.presentation = .voice } else { startVoice?() }
            }
        )
        .padding(.vertical, Self.verticalMargin)
        .frame(height: Self.height)
    }

    private func statusBar(_ summary: AgentDockSummary, captionLine: AgentDockCaptionLine) -> some View {
        // Home's ask bar: a glass capsule, what the agent says on the leading side, the orb on the trailing one.
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if Self.showsPlaceholder(phase: session.phase, presentation: session.presentation) {
                    Text(Self.placeholder)
                        .font(VoiceMuxFont.body)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .lineLimit(1)
                        .accessibilityIdentifier("agent.dock.placeholder")
                } else {
                    conversationLines(summary, captionLine: captionLine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AgentStopBesideOrb(session: session) { orbButton }
        }
        .padding(.leading, 16)
        .frame(maxWidth: .infinity)
        .frame(height: Self.barHeight)
        .ghosttyChromeGlass(in: shape, isInteractive: false)
        .contentShape(shape)
        .onTapGesture { activate(summary) }
        // Ahead of the terminal chrome's own swipes, which would otherwise take a vertical drag here.
        .highPriorityGesture(
            DragGesture(minimumDistance: 8)
                .onEnded { value in
                    let dy = value.translation.height
                    if dy < -Self.dragThreshold {
                        activate(summary)
                    } else if dy > Self.dragThreshold, isConversationOpen {
                        session.presentation = .hidden
                    }
                }
        )
        // The bar never grows: its text stays on one line each, sized for a fixed 68 pt.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(height: Self.height)
    }

    @ViewBuilder
    private func conversationLines(_ summary: AgentDockSummary, captionLine: AgentDockCaptionLine) -> some View {
        Group {
                // All in the caption's line, so the bar, and the terminal above it, keep their size.
                switch captionLine {
                case .pausedForCall:
                    if let audio { AgentPausedForCallCue(audio: audio, identifier: "agent.dock.paused") }
                case .offscreen(let activity):
                    AgentActivityChip(activity: activity, compact: true) { jump?(activity) }
                case .caption(let caption):
                    Text(caption)
                        .font(VoiceMuxFont.font(.caption, weight: .medium))
                        .foregroundStyle(AgentCaptionInk.color(.palette(6), on: .pill, theme: theme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("agent.dock.caption")
                case .none:
                    EmptyView()
                }
                AgentDockLine(line: summary.line, phase: session.phase)
        }
    }

    /// The orb: voice mode, as on Home. During a voice conversation it brings its screen back.
    private var orbButton: some View {
        Button {
            if isConversationOpen, session.mode == .voice {
                session.presentation = .voice
            } else {
                startVoice?()
            }
        } label: {
            AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: Self.orbDiameter(isCompact: isCompactScreen))
                .frame(width: AgentOrbButtonMetrics.target.width, height: AgentOrbButtonMetrics.target.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(startVoice == nil && !(isConversationOpen && session.mode == .voice))
        .accessibilityLabel("Voice")
        .accessibilityHint(isConversationOpen && session.mode == .voice ? "Shows the voice screen." : "Talk to the agent hands-free.")
        .accessibilityIdentifier("agent.dock.voice")
    }

    /// A tap or a swipe up: before any conversation, a text one in the drawer with the keyboard, as Home's bar
    /// does; otherwise the drawer, at the card when the bar reads "Tap to review".
    private func activate(_ summary: AgentDockSummary) {
        Self.activate(session: session, summary: summary, launchesDocked: Self.launchesDocked)
    }

    /// What a tap on the bar does to `session`, for the view and its tests. `launchesDocked` starts the
    /// conversation docked instead, for UI tests that watch the bar from its first moments.
    static func activate(session: AgentSession, summary: AgentDockSummary, launchesDocked: Bool) {
        guard showsPlaceholder(phase: session.phase, presentation: session.presentation) else {
            expand(session: session, reviewing: summary.reviewTargetID)
            return
        }
        if launchesDocked {
            Task { await session.launch(mode: .text, presentation: .docked) }
            return
        }
        session.composerFocusRequested = true
        Task { await session.launch(mode: .text, presentation: .expanded) }
    }

    /// UI tests that watch the bar from a conversation's first moments start it docked, without the drawer
    /// (`VOICEMUX_UI_TEST_DOCKED_LAUNCH=1`).
    private static var launchesDocked: Bool {
        let environment = VoiceMuxProcessEnvironment.current
        return environment["VOICEMUX_UI_TESTING"] == "1" && environment["VOICEMUX_UI_TEST_DOCKED_LAUNCH"] == "1"
    }

    /// VoiceOver hears the bar as one element with actions; without it, the mic stays its own control for
    /// Voice Control and Switch Control.
    private func accessible(_ bar: some View, line: String, captionLine: AgentDockCaptionLine) -> some View {
        let summary = summary
        let paused = audio?.banner ?? AgentAudioCoordinator.interruptedBanner
        let label = captionLine == .pausedForCall ? "Agent, \(paused) \(line)" : "Agent, \(line)"
        return bar
            .accessibilityElement(children: isVoiceOverEnabled ? .ignore : .contain)
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(isVoiceOverEnabled ? .isButton : [])
            // While paused the label says "Tap to resume", so a double tap resumes; opening stays an action.
            .accessibilityAction {
                switch captionLine.activation {
                case .resume: resume()
                case .expand: expand(reviewing: summary.reviewTargetID)
                }
            }
            .accessibilityAction(named: captionLine.activation == .resume ? "Open the conversation" : "Expand") {
                expand(reviewing: summary.reviewTargetID)
            }
            .accessibilityActions {
                // VoiceOver hears the bar as one element, so the chip in it is an action of the bar's; the cue is its activation.
                switch captionLine {
                case .offscreen(let activity) where activity.canJump:
                    Button(activity.text) { jump?(activity) }
                default:
                    EmptyView()
                }
                if let startVoice {
                    Button(session.mode == .voice && isConversationOpen ? "Show voice screen" : "Start voice conversation") {
                        startVoice()
                    }
                }
                if isConversationOpen {
                    Button("End conversation") { Task { await session.end() } }
                }
            }
            .accessibilityIdentifier("agent.dock")
    }

    /// Whether there is a conversation to end; an ended or failed one only lingers on screen.
    private var isConversationOpen: Bool {
        session.phase == .live || session.phase == .connecting
    }

    /// Expands the bar; while it reads "Tap to review", the drawer opens at the card for `reviewing`. When the
    /// drawer can't be shown yet, it opens there once it can.
    private func expand(reviewing: String? = nil) {
        Self.expand(session: session, reviewing: reviewing)
    }

    static func expand(session: AgentSession, reviewing: String? = nil) {
        if let reviewing { session.reviewTargetID = reviewing }
        session.presentation = .expanded
    }

    private func resume() {
        Task { [audio] in await audio?.resume() }
    }

    /// The mic's tap: through the audio coordinator when there is one, so an unmute after a call also resumes
    /// from it.
    static func toggleMic(session: AgentSession, audio: AgentAudioCoordinator?) async {
        if let audio {
            await audio.toggleMic()
        } else {
            await session.toggleMic()
        }
    }
}

/// What the dock's caption line shows, first match first: that a call paused the microphone (tap to resume),
/// the off-screen chip, or the caption.
enum AgentDockCaptionLine: Equatable {
    case pausedForCall
    case offscreen(AgentOffscreenActivity)
    case caption(String)
    case none

    static func make(isPausedForCall: Bool, offscreen: AgentOffscreenActivity?, caption: String?) -> AgentDockCaptionLine {
        if isPausedForCall { return .pausedForCall }
        if let offscreen { return .offscreen(offscreen) }
        if let caption { return .caption(caption) }
        return .none
    }

    /// What activating the dock does (a double tap under VoiceOver).
    enum Activation: Equatable { case resume, expand }

    /// Resuming while a call has paused the microphone, as the cue says; otherwise expanding the dock.
    var activation: Activation { self == .pausedForCall ? .resume : .expand }

    /// Whether `banner` (`AgentAudioCoordinator.banner`) says a call or the headphones' going paused the
    /// conversation.
    @MainActor static func isPausedForCall(banner: String?) -> Bool {
        AgentAudioCoordinator.isResumable(banner)
    }
}

/// "Paused for a call. Tap to resume.", which resumes the microphone the call took. The voice screen has its
/// own banner; this is the dock's and the drawer's.
struct AgentPausedForCallCue: View {
    let audio: AgentAudioCoordinator
    let identifier: String
    var font: Font = VoiceMuxFont.font(.caption2, weight: .semibold)

    var body: some View {
        let isOutputLost = audio.banner == AgentAudioCoordinator.outputLostBanner
        let message = isOutputLost ? AgentAudioCoordinator.outputLostBanner : AgentAudioCoordinator.interruptedBanner
        Button {
            Task { await audio.resume() }
        } label: {
            Label(message, systemImage: isOutputLost ? "headphones" : "phone.fill")
                .labelStyle(AgentPausedForCallLabelStyle())
                .font(font)
                .foregroundStyle(AgentAccent.fill)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(message)
        .accessibilityIdentifier(identifier)
    }
}

private struct AgentPausedForCallLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// Hands `content` whether a call has paused the microphone, following `audio` (which the environment only
/// passes along, unobserved) when there is one.
struct AgentPausedForCallReader<Content: View>: View {
    let audio: AgentAudioCoordinator?
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        if let audio {
            Observing(audio: audio, content: content)
        } else {
            content(false)
        }
    }

    private struct Observing: View {
        @ObservedObject var audio: AgentAudioCoordinator
        let content: (Bool) -> Content

        var body: some View {
            content(AgentDockCaptionLine.isPausedForCall(banner: audio.banner))
        }
    }
}

/// Shows the dock for the agent session in the environment, when there is one and it is docked. The terminal
/// screen puts this above its toolbar keys, so the terminal gives up the bar's height instead of being covered.
struct AgentDockSlot: View {
    @Environment(\.agentDockSession) private var session
    @Environment(\.agentDockApprovals) private var approvals

    var body: some View {
        if let session {
            if let approvals {
                AgentApprovalDockHost(session: session, approvals: approvals)
            } else {
                AgentDockHost(session: session)
            }
        }
    }
}

private struct AgentDockHost: View {
    @ObservedObject var session: AgentSession
    var approvals = AgentDockSummary.Approvals()

    // Not animated: the terminal resizes once when the bar comes or goes, not on every frame of a slide.
    var body: some View {
        if AgentDockView.isShown(phase: session.phase, presentation: session.presentation) {
            AgentDockView(session: session, approvals: approvals)
        }
    }
}

/// The dock host that follows the approval queue, so "Tap to review" goes to the request the terminal highlights.
private struct AgentApprovalDockHost: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var approvals: AgentApprovalCoordinator

    var body: some View {
        AgentDockHost(session: session, approvals: approvals.dockApprovals)
    }
}

/// Puts the calls the agent ran (`AgentActivityTracker.actions`) in the environment as `agentActions`, observed so
/// the bar's caption and the tool cards name each call's target as soon as it runs.
struct AgentActionsSource: ViewModifier {
    @ObservedObject var tracker: AgentActivityTracker

    func body(content: Content) -> some View {
        content.environment(\.agentActions, tracker.actions)
    }
}

private struct AgentActionsKey: EnvironmentKey {
    static let defaultValue: [AgentAction] = []
}

private struct AgentDockSessionKey: EnvironmentKey {
    static let defaultValue: AgentSession? = nil
}

private struct AgentDockApprovalsKey: EnvironmentKey {
    static let defaultValue: AgentApprovalCoordinator? = nil
}

extension EnvironmentValues {
    /// The calls the agent ran, newest last, for naming a transcript's tool records by what they acted on.
    var agentActions: [AgentAction] {
        get { self[AgentActionsKey.self] }
        set { self[AgentActionsKey.self] = newValue }
    }

    /// The agent session whose dock the terminal shows; nil hides the dock (as while the SDK widget is on).
    var agentDockSession: AgentSession? {
        get { self[AgentDockSessionKey.self] }
        set { self[AgentDockSessionKey.self] = newValue }
    }

    /// The approvals the dock follows for "Tap to review"; nil leaves the dock without one.
    var agentDockApprovals: AgentApprovalCoordinator? {
        get { self[AgentDockApprovalsKey.self] }
        set { self[AgentDockApprovalsKey.self] = newValue }
    }
}
