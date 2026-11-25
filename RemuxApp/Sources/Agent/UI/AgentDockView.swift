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
    @Environment(\.remuxAppTheme) private var theme
    @Environment(\.agentStartVoice) private var startVoice
    @Environment(\.agentAudio) private var audio
    /// What the agent does out of sight of the terminal, named in place of the caption, and how to go there.
    @Environment(\.agentOffscreenActivity) private var offscreenActivity
    @Environment(\.agentActivityJump) private var jump

    /// The bar's height including its vertical margins.
    static let height: CGFloat = 60
    static let verticalMargin: CGFloat = 8
    static let cornerRadius: CGFloat = 18
    /// How far a drag must travel up or down before it expands or hides the bar.
    static let dragThreshold: CGFloat = 24

    init(session: AgentSession, approvals: AgentDockSummary.Approvals = AgentDockSummary.Approvals()) {
        self.session = session
        self.approvals = approvals
    }

    /// Whether the bar is on screen: a conversation is connecting, live, or has just ended, and the agent is
    /// docked or expanded.
    static func isShown(phase: AgentPhase, presentation: AgentPresentation) -> Bool {
        guard phase != .idle else { return false }
        switch presentation {
        case .docked, .expanded: return true
        case .hidden, .voice: return false
        }
    }

    /// Whether the bar draws: not while the drawer is up over it.
    static func isVisible(presentation: AgentPresentation) -> Bool {
        presentation != .expanded
    }

    private var summary: AgentDockSummary {
        AgentDockSummary.make(
            phase: session.phase, activity: session.activity, transcript: session.transcript, approvals: approvals
        )
    }

    var body: some View {
        let summary = summary
        AgentPausedForCallReader(audio: audio) { isPaused in
            let captionLine = AgentDockCaptionLine.make(
                isPausedForCall: isPaused, offscreen: offscreenActivity, caption: summary.caption
            )
            accessible(bar(summary, captionLine: captionLine), line: summary.line, captionLine: captionLine)
        }
        // Hidden under the drawer, which stands in for it, yet still laid out, so the terminal keeps its size.
        .opacity(Self.isVisible(presentation: session.presentation) ? 1 : 0)
        .allowsHitTesting(Self.isVisible(presentation: session.presentation))
        .accessibilityHidden(!Self.isVisible(presentation: session.presentation))
        .animation(.easeOut(duration: 0.15), value: session.presentation)
    }

    private func bar(_ summary: AgentDockSummary, captionLine: AgentDockCaptionLine) -> some View {
        // The terminal toolbar's glass, with rounded corners, the width of the toolbar under it.
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return HStack(spacing: 9) {
            AgentMeteredOrb(meter: session.meter, activity: session.activity, diameter: 30)
            VStack(alignment: .leading, spacing: 1) {
                // All in the caption's line, so the bar, and the terminal above it, keep their size.
                switch captionLine {
                case .pausedForCall:
                    if let audio { AgentPausedForCallCue(audio: audio, identifier: "agent.dock.paused") }
                case .offscreen(let activity):
                    AgentActivityChip(activity: activity, compact: true) { jump?(activity) }
                case .caption(let caption):
                    Text(caption)
                        .font(RemuxFont.font(.caption, weight: .medium))
                        .foregroundStyle(AgentCaptionInk.color(.palette(6), on: .pill, theme: theme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("agent.dock.caption")
                case .none:
                    EmptyView()
                }
                Text(summary.line)
                    .font(RemuxFont.font(.subheadline))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("agent.dock.line")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            micButton
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height - Self.verticalMargin * 2)
        .ghosttyChromeGlass(in: shape, isInteractive: false)
        .contentShape(shape)
        .onTapGesture { expand(reviewing: summary.reviewTargetID) }
        // Ahead of the terminal chrome's own swipes, which would otherwise take a vertical drag here.
        .highPriorityGesture(
            DragGesture(minimumDistance: 8)
                .onEnded { value in
                    let dy = value.translation.height
                    if dy < -Self.dragThreshold {
                        expand(reviewing: summary.reviewTargetID)
                    } else if dy > Self.dragThreshold {
                        session.presentation = .hidden
                    }
                }
        )
        // The bar never grows: its text stays on one line each, sized for a fixed 60 pt.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.vertical, Self.verticalMargin)
        .frame(height: Self.height)
    }

    /// VoiceOver hears the bar as one element with actions; without it, the mic stays its own control for
    /// Voice Control and Switch Control.
    private func accessible(_ bar: some View, line: String, captionLine: AgentDockCaptionLine) -> some View {
        let summary = summary
        let label = captionLine == .pausedForCall ? "Agent, \(AgentAudioCoordinator.interruptedBanner) \(line)" : "Agent, \(line)"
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
            .accessibilityAction(named: micActionName) { toggleMic() }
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

    private var micActionName: String {
        session.isMicMuted ? "Unmute microphone" : "Mute microphone"
    }

    /// A tap mutes or unmutes; a long press switches to voice mode. Gestures rather than a Button: a Button's
    /// action also fires on the release that ends a long press.
    private var micButton: some View {
        Image(systemName: session.isMicMuted ? "mic.slash.fill" : "mic.fill")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(session.isMicMuted ? AnyShapeStyle(RemuxAppPalette.rowIconForeground) : AnyShapeStyle(AgentAccent.onFill))
            .frame(width: 34, height: 34)
            .background {
                Circle().fill(session.isMicMuted ? AnyShapeStyle(RemuxAppPalette.rowIconSurface) : AnyShapeStyle(AgentAccent.fill))
            }
            .contentShape(Circle())
            .gesture(AgentLaunchButton.tapOrHold(onTap: toggleMic, onHold: { startVoice?() }))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(micActionName)
            .accessibilityAction { toggleMic() }
            .accessibilityIdentifier("agent.mic")
    }

    /// Expands the bar; while it reads "Tap to review", the drawer opens at the card for `reviewing`. When the
    /// drawer can't be shown yet, it opens there once it can.
    private func expand(reviewing: String? = nil) {
        if let reviewing { session.reviewTargetID = reviewing }
        session.presentation = .expanded
    }

    private func resume() {
        Task { [audio] in await audio?.resume() }
    }

    private func toggleMic() {
        Task { [session, audio] in await Self.toggleMic(session: session, audio: audio) }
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

    /// Whether `banner` (`AgentAudioCoordinator.banner`) says an interruption muted the microphone.
    @MainActor static func isPausedForCall(banner: String?) -> Bool {
        banner == AgentAudioCoordinator.interruptedBanner
    }
}

/// "Paused for a call. Tap to resume.", which resumes the microphone the call took. The voice screen has its
/// own banner; this is the dock's and the drawer's.
struct AgentPausedForCallCue: View {
    let audio: AgentAudioCoordinator
    let identifier: String
    var font: Font = RemuxFont.font(.caption2, weight: .semibold)

    var body: some View {
        Button {
            Task { await audio.resume() }
        } label: {
            Label(AgentAudioCoordinator.interruptedBanner, systemImage: "phone.fill")
                .labelStyle(AgentPausedForCallLabelStyle())
                .font(font)
                .foregroundStyle(AgentAccent.fill)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AgentAudioCoordinator.interruptedBanner)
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

private struct AgentDockSessionKey: EnvironmentKey {
    static let defaultValue: AgentSession? = nil
}

private struct AgentDockApprovalsKey: EnvironmentKey {
    static let defaultValue: AgentApprovalCoordinator? = nil
}

extension EnvironmentValues {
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
