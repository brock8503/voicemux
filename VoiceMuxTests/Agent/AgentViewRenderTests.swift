import AVFAudio
import SwiftUI
import XCTest
@testable import VoiceMux

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

/// Lays out the agent's views in a window, in each state they draw differently, so a view that traps or
/// stops building in one of them fails here rather than only in the UI tests. What each state shows is the UI
/// tests' to check (AgentUITests, AgentE2ETests); these only build and lay the views out.
@MainActor
final class AgentViewRenderTests: XCTestCase {
    private var windows: [UIWindow] = []

    override func tearDown() async throws {
        windows.forEach { $0.isHidden = true }
        windows = []
        try await super.tearDown()
    }

    private static let theme = TerminalTheme.allCases[0]

    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [AgentWindowSummary(id: "@3", index: 2, name: "server", active: true)],
        focusedWindow: "@3", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@3", command: "zsh", path: "/home/kim/svc/api", active: true)]
    ))

    private static let context = AgentContextSnapshot(
        screen: "terminal", server: "mac-mini", session: "work", window: "server", pane: "%3",
        paneCommand: "zsh", panePath: "/home/kim/svc/api"
    )

    private static let offscreen = AgentOffscreenActivity(
        action: AgentAction(
            id: "a1", tool: "read_pane", verb: "reading",
            target: AgentActionTarget(server: "mac", session: "logs", window: nil, pane: "%4", paneCommand: nil, panePath: nil),
            startedAt: ContinuousClock.now
        ),
        shown: AgentTerminalState(
            server: "mac", session: "work", backend: .tmux, windows: [], focusedWindow: nil, focusedPane: nil, panes: []
        )
    )

    // MARK: Hosting

    /// Shows `view` in a phone-sized window and lets SwiftUI build and lay it out.
    @discardableResult
    private func show<V: View>(_ view: V, size: CGSize = CGSize(width: 390, height: 844)) async -> UIViewController {
        let host = UIHostingController(rootView: view.voicemuxAppTheme(Self.theme))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        windows.append(window)
        host.view.frame = window.bounds
        await settle(host)
        return host
    }

    /// Lets the main queue run, as SwiftUI updates from it, then lays the view out.
    private func settle(_ host: UIViewController) async {
        for _ in 0..<3 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }
    }

    /// Fails unless the view under `host` takes some room, which an empty body or a view that never built
    /// would not.
    private func assertDrew(_ host: UIViewController, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let size = host.view.systemLayoutSizeFitting(
            CGSize(width: host.view.bounds.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        XCTAssertGreaterThan(size.height, 0, "drew nothing \(message)", file: file, line: line)
    }

    // MARK: Sessions

    private struct Conversation {
        let session: AgentSession
        let transport: ScriptedAgentTransport
        let router: VoiceMuxToolRouter
        let center: AgentApprovalCenter
        let coordinator: AgentApprovalCoordinator
        let store: AgentApprovalCardStore
        let control: FakeVoiceMuxAppControl
        let audio: AgentAudioCoordinator
        let activity: AgentActivityTracker
        let notifications: NotificationCenter
    }

    private static func call(_ id: String, _ name: String, _ arguments: [String: JSONValue] = [:]) -> AgentScript.Emission {
        .toolCall(id: id, name: name, arguments: .object(arguments))
    }

    /// A conversation whose script answers "chat" with messages, "tools" with a call that runs, one that
    /// fails and one that needs approval, and "host" with an MCP call the host server holds.
    private func makeConversation(microphone granted: Bool = true) -> Conversation {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, match: "chat", emit: [
                .user(text: "what is running?"),
                .agent(text: "Checking the pane.", final: false),
                .agent(text: "Your server is running on port 8080, and the logs look clean.", final: true),
                .activity(.thinking),
            ]),
            .init(on: .text, match: "tools", emit: [
                Self.call("t1", "list_servers"),
                Self.call("t2", "read_pane", ["pane": .string("%9")]),
                Self.call("t3", "run_command", ["command": .string("make serve ENV=staging")]),
            ]),
            .init(on: .text, match: "host", emit: [
                .mcpApproval(id: "t9", name: "host_run", arguments: .object([
                    "target": .string("work:2"), "command": .string("uptime"),
                ])),
            ]),
            .init(on: .text, match: "speak", emit: [.activity(.speaking), .audioLevel(0.6)]),
        ])
        let (session, transport) = makeSession(script: script)
        let control = FakeVoiceMuxAppControl()
        control.screenValue = Self.screen
        let center = AgentApprovalCenter()
        let activity = AgentActivityTracker()
        let router = VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(), approvals: center, redactor: IdentityRedactor(), activity: activity
        )
        session.toolHandler = { call in
            if call.id == "t2" { return .failure(message: "No such pane: %9", userRejected: false) }
            return await router.handle(call)
        }
        session.hostServerName = { "mac-mini" }
        let coordinator = AgentApprovalCoordinator(center: center, router: router, session: session)
        let store = AgentApprovalCardStore(
            center: center, coordinator: coordinator, session: session, screen: { control.screen }, now: { .now },
            announce: { _ in }
        )
        let log = AgentAudioCoordinatorTests.CallLog()
        let notifications = NotificationCenter()
        let audio = AgentAudioCoordinator(
            session: session,
            dictation: AgentAudioCoordinatorTests.FakeDictation(log: log),
            permission: AgentAudioCoordinatorTests.FakePermission(granted: granted, log: log),
            notificationCenter: notifications,
            activateAudioSession: {}
        )
        return Conversation(
            session: session, transport: transport, router: router, center: center, coordinator: coordinator,
            store: store, control: control, audio: audio, activity: activity, notifications: notifications
        )
    }

    /// Starts `c` in `mode` and plays every exchange of its script, leaving a transcript with messages,
    /// tool cards in each state and two approvals waiting.
    private func play(_ c: Conversation, mode: AgentMode = .text) async {
        await c.session.launch(mode: mode)
        let live = await agentWaitUntil { c.session.phase == .live }
        XCTAssertTrue(live, "the conversation went live")
        for text in ["chat", "tools", "host"] { await c.session.send(text) }
        let settled = await agentWaitUntil {
            c.session.toolRecord("t3")?.status == .awaitingApproval && c.session.toolRecord("t2") != nil
        }
        XCTAssertTrue(settled, "the tool calls landed")
    }

    private func approvalCard(_ c: Conversation) -> (AgentToolRecord) -> AnyView? {
        { record in
            guard c.store.state(for: record) != nil else { return nil }
            return AnyView(AgentApprovalCardSlot(record: record, store: c.store))
        }
    }

    // MARK: Transcript and drawer

    func testTheDrawerDrawsATranscriptOfMessagesToolsAndApprovals() async {
        let c = makeConversation()
        await play(c)
        c.session.presentation = .expanded

        let drawer = AgentDrawerView(session: c.session, context: Self.context, approvalCard: approvalCard(c), typeFreely: c.router)
            .environment(\.agentStartVoice, AgentStartVoiceAction(audio: c.audio, docking: nil))
            .environment(\.agentOffscreenActivity, Self.offscreen)
            .environment(\.agentActivityJump, { _ in })
        let host = await show(drawer)
        assertDrew(host)

        // The same transcript under a narrow width, where bubbles wrap, and after the approvals are answered.
        await show(AgentTranscriptView(session: c.session, approvalCard: approvalCard(c)), size: CGSize(width: 240, height: 500))
        // Answering redraws the cards as they go.
        c.store.approve("t3")
        c.store.deny("t9")
        await settle(host)
    }

    func testTheDrawerDrawsBeforeAndAfterTheConversation() async {
        let c = makeConversation()
        let idle = await show(AgentDrawerView(session: c.session, context: AgentContextSnapshot(screen: "home")))
        await c.session.launch(mode: .text)
        _ = await agentWaitUntil { c.session.phase == .live }
        await settle(idle)
        await c.session.end(reason: "Conversation ended")
        await settle(idle)
        assertDrew(idle)
    }

    func testTheDrawersOrbNamesTheConnectionForVoiceOver() {
        XCTAssertEqual(AgentDrawerView.connectionDescription(.live), "connected")
        XCTAssertEqual(AgentDrawerView.connectionDescription(.connecting), "connecting")
        XCTAssertEqual(AgentDrawerView.connectionDescription(.idle), "ended")
        XCTAssertEqual(AgentDrawerView.connectionDescription(.ended(reason: nil)), "ended")
        XCTAssertEqual(AgentDrawerView.connectionDescription(.failed(message: "x")), "ended")
    }

    func testToolCardsDrawEveryStatus() async {
        let statuses: [AgentToolStatus] = [.running, .done, .failed("Pane %9 is gone"), .awaitingApproval, .denied]
        let cards = VStack {
            ForEach(Array(statuses.enumerated()), id: \.offset) { index, status in
                AgentToolCardView(record: AgentToolRecord(
                    id: "t\(index)", name: "run_command",
                    summary: String(repeating: "command: \"make test\" ", count: index + 1), status: status
                ))
            }
        }
        let host = await show(cards)
        assertDrew(host)
    }

    func testBubblesChipsAndIndicatorsDraw() async {
        let views = VStack {
            AgentBubbleView(id: "m1", text: "what is running?", isUser: true, maxWidth: 300)
            AgentBubbleView(id: "m2", text: "Your server is running.", isUser: false, maxWidth: 300)
            AgentContextChips(context: Self.context)
            AgentContextChips(context: AgentContextSnapshot(screen: "home"))
            AgentTypingIndicator()
            AgentActivityChip(activity: Self.offscreen, onJump: {})
            AgentActivityChip(activity: Self.offscreen, compact: true, onJump: {})
        }
        let host = await show(views)
        assertDrew(host)
    }

    func testTheComposerDrawsEnabledAndDisabled() async {
        struct Composer: View {
            @State var text: String
            let isEnabled: Bool
            var body: some View { AgentComposerView(text: $text, isEnabled: isEnabled, onSend: { _ in }) }
        }
        let host = await show(VStack {
            Composer(text: "", isEnabled: true)
            Composer(text: "make test", isEnabled: true)
            Composer(text: "", isEnabled: false)
        })
        assertDrew(host)
    }

    /// The first view under `root`, depth first, of type `T`.
    private func descendant<T: UIView>(_ type: T.Type, of root: UIView) -> T? {
        if let match = root as? T { return match }
        for child in root.subviews {
            if let match = descendant(type, of: child) { return match }
        }
        return nil
    }

    func testTheComposerSendsTheTrimmedDraftOnReturnAndClearsIt() async throws {
        @MainActor final class Sent { var messages: [String] = [] }
        struct Composer: View {
            @State var text = ""
            @State var focus = true
            let sent: Sent
            var body: some View {
                AgentComposerView(text: $text, isEnabled: true, focusRequest: $focus, onSend: { sent.messages.append($0) })
            }
        }
        let sent = Sent()
        let host = await show(Composer(sent: sent))
        let field = try XCTUnwrap(descendant(GhosttyComposerUITextView.self, of: host.view))

        field.text = "  make test \n"
        field.delegate?.textViewDidChange?(field)
        await settle(host)
        field.onHardwareReturn?()
        await settle(host)
        XCTAssertEqual(sent.messages, ["make test"])
        XCTAssertEqual(field.text, "", "sending clears the draft")

        // An empty draft sends nothing.
        field.onHardwareReturn?()
        XCTAssertEqual(sent.messages, ["make test"])
    }

    func testTheDrawerShowsTheMicrophoneBannerAndThePausedCue() async {
        let denied = makeConversation(microphone: false)
        await denied.audio.startVoice()
        XCTAssertEqual(denied.audio.banner, AgentAudioCoordinator.microphoneDeniedBanner)
        let banner = await show(AgentDrawerView(session: denied.session, context: Self.context)
            .environment(\.agentStartVoice, AgentStartVoiceAction(audio: denied.audio, docking: nil)))
        assertDrew(banner)
        denied.audio.dismissBanner()
        await settle(banner)

        let paused = makeConversation()
        await paused.audio.startVoice()
        _ = await agentWaitUntil { paused.session.phase == .live }
        let drawer = await show(AgentDrawerView(session: paused.session, context: Self.context)
            .environment(\.agentStartVoice, AgentStartVoiceAction(audio: paused.audio, docking: nil)))
        paused.notifications.post(
            name: AVAudioSession.interruptionNotification, object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        let muted = await agentWaitUntil { paused.session.isMicMuted }
        XCTAssertTrue(muted, "a call paused the microphone")
        await settle(drawer)
        assertDrew(drawer)
    }

    // MARK: Dock, voice screen and launch buttons

    func testTheDockDrawsEachActivityAndPhase() async {
        let c = makeConversation()
        let dock = await show(AgentDockView(session: c.session, approvals: AgentDockSummary.Approvals())
            .environment(\.agentAudio, c.audio)
            .environment(\.agentStartVoice, AgentStartVoiceAction(audio: c.audio, docking: nil)))
        await play(c)
        c.session.presentation = .docked
        await settle(dock)
        await c.session.send("speak")
        await settle(dock)

        let slot = await show(AgentDockSlot()
            .environment(\.agentDockSession, c.session)
            .environment(\.agentDockApprovals, c.coordinator)
            .environment(\.agentOffscreenActivity, Self.offscreen))
        await show(AgentDockSlot().environment(\.agentDockSession, c.session))
        assertDrew(slot)
        await c.session.end(reason: nil)
        await settle(dock)
    }

    func testTheVoiceScreenDrawsCaptionsToolsAndApprovals() async {
        let c = makeConversation()
        await play(c, mode: .voice)
        c.session.presentation = .voice
        let voice = await show(AgentVoiceView(
            session: c.session, audio: c.audio, context: Self.context, approvals: c.coordinator.dockApprovals,
            activity: c.activity
        ))
        await c.session.send("speak")
        await settle(voice)
        assertDrew(voice)

        let off = AgentVoiceTerminal(isShown: false, open: {})
        await show(AgentVoiceView(session: c.session, audio: c.audio, context: AgentContextSnapshot(screen: "home"), terminal: off))
        await c.session.toggleMic()
        await settle(voice)
        await c.session.end(reason: "Conversation ended")
        await settle(voice)
    }

    func testTheLaunchButtonsDrawInEachPhase() async {
        let c = makeConversation()
        let buttons = await show(VStack {
            AgentLaunchButton(agent: c.session)
            AgentToolbarLaunchSlot(width: 38, height: 38).environment(\.agentDockSession, c.session)
        }.environment(\.agentStartVoice, AgentStartVoiceAction(audio: c.audio, docking: nil)))
        await c.session.launch(mode: .text)
        _ = await agentWaitUntil { c.session.phase == .live }
        await settle(buttons)
        await c.session.end(reason: nil)
        await settle(buttons)
        assertDrew(buttons)
    }

    // MARK: Highlights

    func testHighlightOutlinesDrawOverTheirAnchors() async {
        let highlights = [
            AgentHighlight(id: "approval:t1", target: .pane("%3"), style: .approval, label: AgentHighlight.approvalLabel),
            AgentHighlight(
                id: "action:t2", target: .pane("%4"), style: .action, label: "typing", verb: "typing",
                animation: .paneFlash, isTyping: true, session: "work"
            ),
            AgentHighlight(
                id: "action:t3", target: .window("@3"), style: .action, label: "renaming", verb: "renaming",
                animation: .tabPulse, session: "work", windowKey: "2"
            ),
        ]
        let regions: [String: AgentHighlightRegion] = ["approval:t1": .pane(UUID())]
        let outlines = AgentOutline.outlines(for: highlights, regions: regions)
        XCTAssertEqual(outlines.count, 3)

        let screen = VStack(spacing: 8) {
            Color.gray.frame(height: 40).agentWindowFrame("2")
            HStack(spacing: 8) {
                Color.gray.agentPaneFrame("%3")
                Color.gray.agentPaneFrame("%4")
            }
        }
        .agentOutlineOverlay { frames in
            AgentHighlightOverlay(
                outlines: outlines,
                typingPanes: frames.panes["%4"].map { [$0] } ?? [],
                anchors: { $0.anchor(panes: frames.panes, windows: frames.windows, others: frames.others) }
            )
        }
        let host = await show(screen)
        assertDrew(host)
    }

    // MARK: Settings

    func testSettingsDrawsAStoredConfigurationAndAnEmptyOne() async {
        let stored = AgentSettingsActions(
            configuration: {
                AgentConfiguration(
                    agentID: "agent_123", tokenEndpoint: URL(string: "https://example.com/token"), voiceEnabled: true,
                    hostServerName: "mac-mini"
                )
            },
            hasStoredSecret: { true },
            save: { _, _ in },
            removeSecret: {}
        )
        let empty = AgentSettingsActions(configuration: { nil }, hasStoredSecret: { false }, save: { _, _ in }, removeSecret: {})
        let insecure = AgentSettingsActions(
            configuration: {
                AgentConfiguration(agentID: "agent_123", tokenEndpoint: URL(string: "http://example.com/token"), voiceEnabled: false)
            },
            hasStoredSecret: { false }, save: { _, _ in }, removeSecret: {}
        )
        for actions in [stored, empty, insecure] {
            let host = await show(List { AgentSettingsSection() }.environment(\.agentSettingsActions, actions))
            assertDrew(host)
        }
        await show(List { AgentSettingsSection() })
    }

    #if DEBUG
    func testTheDeveloperSectionDrawsWithItsActions() async {
        let actions = AgentDeveloperActions(isEnabled: { true }, setEnabled: { _ in })
        let host = await show(List { AgentDeveloperSection() }.environment(\.agentDeveloperActions, actions))
        assertDrew(host)
    }
    #endif
}
