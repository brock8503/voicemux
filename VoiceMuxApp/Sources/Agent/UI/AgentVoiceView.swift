import SwiftUI

/// Hands-free voice mode: a large orb that follows the audio, what the agent is doing, its latest line, what it
/// heard, and a ticker of its last tool calls, with mute and end controls. The agent's sheet shows it at full
/// height while the agent's presentation is `.voice` (`AgentSheetPresenter`), and swiping it down leaves it.
/// It covers the terminal, so the ticker shows what the agent does, and where: each chip names its tool and target,
/// and the orb pulses as each call begins. A call needing approval shows "!" and runs once its drawer card is tapped.
struct AgentVoiceView: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var audio: AgentAudioCoordinator
    let context: AgentContextSnapshot
    /// The approval queue as the dock follows it: which calls awaiting approval already run.
    var approvals = AgentDockSummary.Approvals()
    /// Where the "!" control and escape go: the drawer behind, over a terminal or on Home.
    var terminal = AgentVoiceTerminal.shown
    /// The calls the router runs, for the ticker's targets and the orb's pulse.
    @ObservedObject var activity = AgentActivityTracker()

    @Environment(\.voicemuxAppTheme) private var theme
    private var shownTheme: TerminalTheme { theme ?? TerminalSettings.default.theme }
    /// The selected terminal screen's location and menu; no location on Home.
    @Environment(TerminalLocationBridge.self) private var locationBridge: TerminalLocationBridge?
    /// How visible this copy of the terminal's location row is, against the terminal's own above the sheet.
    @Environment(AgentDrawerEdge.self) private var sheetEdge: AgentDrawerEdge?
    /// Set while no agent is set up (`RootView`): the screen then offers the agent's settings.
    @Environment(\.agentSetUp) private var setUp
    @Environment(\.agentDrawerDocking) private var docking
    /// The terminal's menu, open over this screen from a part of the top row; nil while closed.
    @State private var menuLevel: TerminalNavigationMenuLevel?
    @State private var menuSource: GhosttyLocationTitlePart?

    static let orbDiameter: CGFloat = 150
    /// A landscape phone, or the largest text sizes, are short: a smaller orb and gaps leave the caption its lines.
    static let compactOrbDiameter: CGFloat = 72
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var isShort: Bool { verticalSizeClass == .compact || dynamicTypeSize >= .accessibility3 }
    /// On a phone on its side at the accessibility sizes there is no room for the orb: the top row, the line and the
    /// controls take the height, and the activity label above the line still says what the agent is doing.
    var showsOrb: Bool { !(verticalSizeClass == .compact && dynamicTypeSize.isAccessibilitySize) }

    var body: some View {
        let captions = AgentCaptions.make(session.transcript, actions: activity.actions)
        VStack(spacing: 0) {
            topBar
            banner
            Spacer(minLength: isShort ? 4 : 16)
            if showsOrb {
                AgentMeteredOrb(
                    meter: session.meter, activity: session.activity,
                    diameter: isShort ? Self.compactOrbDiameter : Self.orbDiameter,
                    pulseKey: AgentOrb.pulseKey(activity.actions)
                )
                    .padding(.bottom, isShort ? 10 : 30)
            }
            Text(Self.activityLabel(phase: session.phase, activity: session.activity, isMicMuted: session.isMicMuted))
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .tracking(2.5)
                .foregroundStyle(AgentAccent.fill)
                .accessibilityIdentifier("agent.voice.activity")
                .padding(.bottom, isShort ? 6 : 16)
            captionLines(captions)
            Spacer(minLength: isShort ? 4 : 16)
            ticker(captions.ticker)
                .padding(.bottom, isShort ? 8 : 24)
            controls
        }
        .padding(.horizontal, 16)
        .padding(.top, topBarTop)
        .padding(.bottom, isShort ? 4 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // A soft glow of the accent behind the orb.
            RadialGradient(
                colors: [AgentAccent.fill.color(for: theme).opacity(0.22), .clear],
                center: UnitPoint(x: 0.5, y: 0.38),
                startRadius: 0,
                endRadius: 300
            )
            .background(VoiceMuxAppPalette.background)
            .ignoresSafeArea()
        }
        .overlay(alignment: .topTrailing) { navigationMenu }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.voice")
        // VoiceOver can't swipe the sheet down; escape steps down as a swipe does.
        .accessibilityAction(.escape) {
            if let presentation = AgentSheetDetents.escape(from: .voice, isDrawerAvailable: terminal.isShown) {
                session.presentation = presentation
            }
        }
    }

    // MARK: Top bar

    /// Where the terminal is, as its own top row shows it: each part, and the navigation button, opens the
    /// terminal's menu right here, over the sheet, which stays as it is. On Home, with no terminal, the context line as plain text. Swiping
    /// the sheet down leaves the voice screen; in landscape, where it can't, `showConversationButton` does.
    @ViewBuilder private var topBar: some View {
        if let locationBridge, let location = locationBridge.location {
            let opacity = sheetEdge?.chromeFade.sheet ?? 1
            GhosttyLocationTitleBar(
                location: location,
                topLevelNoun: locationBridge.topLevelNoun,
                identifierPrefix: "agent.voice",
                onShowNavigation: { openMenu(from: .menu) },
                onShowWindows: { openMenu(from: .window) },
                onShowPanes: locationBridge.opensPanes ? { openMenu(from: .pane) } : nil,
                onShowSessions: { openMenu(from: .session) }
            )
            // Never on screen together with the terminal's own row: this one fades out as the sheet is dragged
            // down, before that one fades in (`AgentSheetChromeFade`), with the agent's outline on its windows button.
            .modifier(AgentVoiceLocationRowChrome(opacity: opacity, windowOutline: locationBridge.windowOutline))
        } else {
            Text(Self.contextLine(context))
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(AgentCaptionInk.color(.secondary, on: .pill, theme: theme))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
    }

    /// Docks the agent, then opens the terminal's menu from `part` of its location.
    /// Opens the terminal's menu over this screen at `part`'s level; a tap on the part that opened it closes it,
    /// and one on another part moves it to that part's level. Without the screen's menu to show here, the agent
    /// docks and the screen opens its own.
    private func openMenu(from part: GhosttyLocationTitlePart) {
        guard let menu = locationBridge?.menu, let level = menu.level(part) else {
            locationBridge?.openMenu(from: part) { present in
                if let docking { docking.presentAfterDocking(present) } else { present() }
            }
            return
        }
        if menuLevel != nil, menuSource == part {
            closeMenu()
            return
        }
        menuSource = part
        withAnimation(.snappy(duration: menuLevel == nil ? 0.22 : 0.16)) { menuLevel = level }
    }

    private func closeMenu() {
        withAnimation(.snappy(duration: 0.2)) {
            menuLevel = nil
            menuSource = nil
        }
    }

    /// How dark the shade behind the open menu is: enough that the glass menu reads over the glowing orb.
    static let menuShadeOpacity = 0.38

    /// The terminal's menu, below the top row, over a soft shade that fades in and out with it; a tap anywhere
    /// else closes it.
    private var navigationMenu: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                if let level = menuLevel, let menu = locationBridge?.menu {
                    // Over the whole sheet, the top row too, but it takes no touches: the row's parts still move
                    // the menu.
                    Color.black.opacity(Self.menuShadeOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    // Below the top row, so a tap on another of its parts moves the menu there instead.
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture { closeMenu() }
                        .accessibilityHidden(true)
                        .padding(.top, menuTop)
                    menu.view(
                        Binding(get: { level }, set: { menuLevel = $0 }),
                        proxy.size.height - menuTop - 8,
                        proxy.size.width,
                        menuSource == .menu,
                        { closeMenu() }
                    )
                    .padding(.top, menuTop)
                    .padding(.trailing, 12)
                    .transition(.scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity))
                }
            }
        }
    }

    /// The top row's distance from the sheet's top: 12 pt clear of the grabber's foot (5 pt down, 5 pt tall), as
    /// the terminal's own row sits below the status bar. A landscape phone keeps it tight, for height.
    private var topBarTop: CGFloat { isShort ? 4 : 22 }

    /// Below the top row, as the terminal's menu sits below its own.
    private var menuTop: CGFloat { topBarTop + 56 }

    /// A pause's "Tap to resume", which brings back what a call or the headphones' going paused.
    @ViewBuilder
    private var banner: some View {
        if let message = audio.banner, AgentAudioCoordinator.isResumable(message) {
            Button {
                Task { await audio.resume() }
            } label: {
                Text(message)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(VoiceMuxAppPalette.rowSurface)
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            .accessibilityIdentifier("agent.voice.banner")
        }
    }

    // MARK: Captions

    @ViewBuilder
    private func captionLines(_ captions: AgentCaptions) -> some View {
        VStack(spacing: 14) {
            if let line = AgentVoiceSetUpButtons.caption(setUp, session.phase)
                ?? Self.captionLine(phase: session.phase, captions: captions) {
                Text(line)
                    .font(VoiceMuxFont.font(.title2))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 8 : 6)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("agent.voice.caption")
            }
            // With no agent set up the caption says so; the way to set one up goes under it, as in the drawer.
            if let setUp { AgentVoiceSetUpButtons(setUp: setUp) }
            if let heard = captions.heardLine {
                Text("You: \u{201C}\(heard)\u{201D}")
                    .font(VoiceMuxFont.terminalInput)
                    .foregroundStyle(AgentCaptionInk.color(.secondary, on: .drawer, theme: theme))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .accessibilityIdentifier("agent.voice.heard")
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Ticker

    private func ticker(_ items: [AgentCaptions.TickerItem]) -> some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                chip(Self.chip(for: item.record, target: item.target, approvals: approvals))
            }
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recent actions")
    }

    @ViewBuilder
    private func chip(_ chip: Chip) -> some View {
        // Filled pills in the theme's cyan, as the tool cards name their tools; one awaiting approval in palette 3.
        let tone: AgentCaptionInk.Tone = chip.needsApproval ? .palette(3) : .palette(6)
        let surface = AgentCaptionInk.Surface.toolCard(tint: tone)
        let label = Text(chip.text)
            .font(VoiceMuxFont.font(.caption, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(Color(uiColor: AgentCaptionInk.surfaceColor(surface, theme: shownTheme))))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(chip.needsApproval ? shownTheme.paletteColor(3) : VoiceMuxAppPalette.separator.color(for: theme))
            )
            .foregroundStyle(AgentCaptionInk.color(tone, on: surface, theme: theme))
        if chip.isReviewable {
            Button {
                // The card is in the drawer, which opens at it once the voice screen has gone.
                terminal.leave(session, to: .expanded, reviewing: chip.id)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .accessibilityLabel(chip.accessibilityLabel)
            .accessibilityHint("Opens the request to review it.")
            .accessibilityIdentifier("agent.voice.tool.\(chip.id)")
        } else {
            label
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(chip.accessibilityLabel)
                .accessibilityIdentifier("agent.voice.tool.\(chip.id)")
        }
    }

    // MARK: Controls

    private var isConversationOpen: Bool {
        session.phase == .live || session.phase == .connecting
    }

    private var controls: some View {
        HStack(spacing: 48) {
            showConversationButton
            roundButton(
                session.isMicMuted ? "mic.slash.fill" : "mic.fill",
                label: session.isMicMuted ? "Unmute microphone" : "Mute microphone",
                identifier: "agent.voice.mute",
                // Outlined and neutral while listening; filled with the accent while muted, so muting stands out.
                fill: session.isMicMuted ? AnyShapeStyle(AgentAccent.fill) : AnyShapeStyle(VoiceMuxAppPalette.rowIconSurface),
                foreground: session.isMicMuted
                    ? AnyShapeStyle(AgentAccent.onFill) : AnyShapeStyle(VoiceMuxAppPalette.rowIconForeground),
                stroke: AnyShapeStyle(VoiceMuxAppPalette.separator)
            ) {
                // Through the coordinator, so an unmute after a call also resumes from it.
                Task { await audio.toggleMic() }
            }
            .disabled(!isConversationOpen)
            roundButton(
                "xmark",
                label: isConversationOpen ? "End conversation" : "Close",
                identifier: "agent.voice.end",
                // Red, as ending the call is the one thing here that can't be undone.
                fill: AnyShapeStyle(shownTheme.paletteColor(1).opacity(0.18)),
                foreground: AnyShapeStyle(shownTheme.paletteColor(1)),
                stroke: AnyShapeStyle(shownTheme.paletteColor(1).opacity(0.45))
            ) {
                // Back to the dock, which shows the end line for its while and then goes.
                session.presentation = .docked
                if isConversationOpen { Task { await session.end() } }
            }
        }
    }

    func roundButton(
        _ systemName: String,
        label: String,
        identifier: String,
        fill: AnyShapeStyle,
        foreground: AnyShapeStyle,
        stroke: AnyShapeStyle,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(width: 64, height: 64)
                .background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(stroke, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - What the voice screen says

extension AgentVoiceView {
    /// One ticker chip: the tool's name, its target when known, and a mark for its status.
    struct Chip: Equatable, Identifiable {
        let id: String
        /// What the chip shows, as "read_pane · 2:server ✓".
        let text: String
        /// What VoiceOver reads, as "read_pane, done, 2:server".
        let accessibilityLabel: String
        /// Waiting for the user's approval.
        let needsApproval: Bool
        /// Tapping the chip opens its card in the drawer: it needs approval.
        var isReviewable = false
    }

    /// The chip for `record`, which acts on `target` (as `AgentActionPhrase.target` names it).
    static func chip(
        for record: AgentToolRecord,
        target: String? = nil,
        approvals: AgentDockSummary.Approvals
    ) -> Chip {
        let (mark, status, needsApproval): (String, String, Bool)
        switch record.status {
        case .running: (mark, status, needsApproval) = ("\u{2026}", "running", false)
        case .done: (mark, status, needsApproval) = ("\u{2713}", "done", false)
        case .failed: (mark, status, needsApproval) = ("\u{2715}", "failed", false)
        case .denied: (mark, status, needsApproval) = ("\u{2715}", "denied", false)
        case .awaitingApproval:
            // An approved call runs while its record still awaits the answer to the agent.
            (mark, status, needsApproval) = approvals.running.contains(record.id)
                ? ("\u{2026}", "running", false)
                : ("!", "needs approval", true)
        }
        let name = [record.name, target].compactMap { $0 }.joined(separator: " \u{00B7} ")
        return Chip(
            id: record.id,
            text: "\(name) \(mark)",
            accessibilityLabel: [record.name, status, target].compactMap { $0 }.joined(separator: ", "),
            needsApproval: needsApproval,
            isReviewable: needsApproval
        )
    }

    /// The word over the captions, shown uppercase: what the agent is doing, or where the conversation is.
    static func activityLabel(phase: AgentPhase, activity: AgentActivity, isMicMuted: Bool) -> String {
        switch phase {
        case .connecting: return "CONNECTING"
        case .idle, .ended: return "ENDED"
        case .failed: return "DISCONNECTED"
        case .live:
            switch activity {
            case .listening: return isMicMuted ? "MUTED" : "LISTENING"
            case .thinking: return "THINKING"
            case .speaking: return "SPEAKING"
            }
        }
    }

    /// The agent's latest line, in quotes, or why the conversation stopped once it has.
    static func captionLine(phase: AgentPhase, captions: AgentCaptions) -> String? {
        switch phase {
        case .failed(let message): return message
        case .ended(let reason?): return reason
        case .idle, .connecting, .live, .ended(nil):
            return captions.agentLine.map { "\u{201C}\($0)\u{201D}" }
        }
    }

    /// Where the agent is looking, over the orb: the session and window, or the screen on Home.
    static func contextLine(_ context: AgentContextSnapshot) -> String {
        // The window goes by its name (`AgentContextSnapshot.window`), never by tmux's id; an unnamed one is left out.
        let parts = [context.session, context.window].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? context.screen : parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - Leaving it for the drawer

/// Where the voice screen's "!" control takes the agent. The drawer is hosted over a
/// terminal and on Home alike (on Home it collapses to the Ask bar rather than the dock), so wherever either is
/// behind the voice screen the controls only change the presentation. Only while neither is (the app still
/// loading, say) do they open the terminal kept behind first, when there is one. The end button always works.
struct AgentVoiceTerminal {
    /// A terminal or Home is behind the voice screen, with the drawer and its collapsed form (dock or Ask bar).
    let isShown: Bool
    /// Opens the terminal kept behind, through the same path as opening its session; nil without one.
    let open: (@MainActor () -> Void)?

    static let shown = AgentVoiceTerminal(isShown: true, open: nil)

    /// How the controls leave the voice screen.
    enum Exit: Equatable {
        /// The drawer and its collapsed form are behind it: only the presentation changes.
        case inPlace
        /// Nothing hosts the drawer: the terminal kept behind opens first.
        case openingTerminal
    }

    var exit: Exit {
        isShown || open == nil ? .inPlace : .openingTerminal
    }

    /// Leaves the voice screen for `presentation` (the drawer at the card for `reviewing`, when given), opening
    /// the terminal kept behind first when nothing hosts the drawer.
    @MainActor func leave(_ session: AgentSession, to presentation: AgentPresentation, reviewing: String? = nil) {
        if exit == .openingTerminal { open?() }
        if let reviewing { session.reviewTargetID = reviewing }
        session.presentation = presentation
    }
}

/// The voice screen with the approval queue it follows, when there is one.
struct AgentVoiceScreen: View {
    let session: AgentSession
    let audio: AgentAudioCoordinator
    let context: AgentContextSnapshot
    let approvals: AgentApprovalCoordinator?
    let terminal: AgentVoiceTerminal
    let activity: AgentActivityTracker

    var body: some View {
        if let approvals {
            AgentVoiceApprovalsHost(
                session: session, audio: audio, context: context, approvals: approvals, terminal: terminal,
                activity: activity
            )
        } else {
            AgentVoiceView(session: session, audio: audio, context: context, terminal: terminal, activity: activity)
        }
    }
}

private struct AgentVoiceApprovalsHost: View {
    let session: AgentSession
    let audio: AgentAudioCoordinator
    let context: AgentContextSnapshot
    @ObservedObject var approvals: AgentApprovalCoordinator
    let terminal: AgentVoiceTerminal
    let activity: AgentActivityTracker

    var body: some View {
        AgentVoiceView(
            session: session, audio: audio, context: context, approvals: approvals.dockApprovals, terminal: terminal,
            activity: activity
        )
    }
}

/// Starts voice mode from wherever the UI offers it (the launch button, the dock's mic, the drawer), then
/// `AgentAudioCoordinator.startVoice()` takes over. Every way into voice goes through here. From the agent's own
/// sheet, voice is the same sheet at full height, so it starts at once; anywhere else, with another
/// presentation waiting, the agent docks first.
struct AgentStartVoiceAction {
    let audio: AgentAudioCoordinator
    let docking: AgentDrawerDocking?

    @MainActor func callAsFunction() {
        let start: () -> Void = { [audio] in
            Task { @MainActor in await audio.startVoice() }
        }
        if let docking, !docking.isSheetPresented || docking.queuedCount > 0 {
            docking.presentAfterDocking(start)
        } else {
            start()
        }
    }
}

private struct AgentStartVoiceKey: EnvironmentKey {
    static let defaultValue: AgentStartVoiceAction? = nil
}

private struct AgentAudioKey: EnvironmentKey {
    static let defaultValue: AgentAudioCoordinator? = nil
}

extension EnvironmentValues {
    /// Starts voice mode; nil where there is no agent to talk to.
    var agentStartVoice: AgentStartVoiceAction? {
        get { self[AgentStartVoiceKey.self] }
        set { self[AgentStartVoiceKey.self] = newValue }
    }

    /// Hands the microphone between dictation and the agent, and owns its mute; nil where there is no agent.
    var agentAudio: AgentAudioCoordinator? {
        get { self[AgentAudioKey.self] }
        set { self[AgentAudioKey.self] = newValue }
    }
}

extension View {
    /// Offers starting voice mode, and the microphone's coordinator, to the views inside (`agentStartVoice`,
    /// `agentAudio`). The agent's sheet shows the voice screen (`agentSheet`).
    func agentVoiceMode(audio: AgentAudioCoordinator, docking: AgentDrawerDocking) -> some View {
        environment(\.agentStartVoice, AgentStartVoiceAction(audio: audio, docking: docking))
            .environment(\.agentAudio, audio)
    }
}
