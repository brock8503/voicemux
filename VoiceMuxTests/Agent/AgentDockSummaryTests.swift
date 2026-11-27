import XCTest
@testable import VoiceMux

final class AgentDockSummaryTests: XCTestCase {
    private func tool(_ name: String, _ status: AgentToolStatus, summary: String = "") -> AgentTranscriptItem {
        .tool(AgentToolRecord(id: "t-\(name)", name: name, summary: summary, status: status))
    }

    private func agent(_ text: String, id: String = "a") -> AgentTranscriptItem {
        .agent(id: id, text: text, isFinal: true)
    }

    private func make(
        _ phase: AgentPhase = .live,
        _ activity: AgentActivity = .listening,
        _ transcript: [AgentTranscriptItem] = [],
        reviewing: String? = nil,
        running: Set<String> = []
    ) -> AgentDockSummary {
        AgentDockSummary.make(
            phase: phase, activity: activity, transcript: transcript,
            approvals: AgentDockSummary.Approvals(reviewTargetID: reviewing, running: running)
        )
    }

    func testConnecting() {
        XCTAssertEqual(make(.connecting), AgentDockSummary(caption: nil, line: "Connecting…"))
    }

    func testFailedShowsMessage() {
        XCTAssertEqual(make(.failed(message: "No network"), .listening, [agent("hi")]).line, "No network")
    }

    func testEndedShowsReasonOrDefault() {
        XCTAssertEqual(make(.ended(reason: "Timed out")).line, "Timed out")
        XCTAssertEqual(make(.ended(reason: nil)).line, "Conversation ended")
    }

    func testRunningToolCaptionWithLastAgentText() {
        let s = make(.live, .thinking, [agent("Checking the pane"), tool("read_pane", .running)])
        XCTAssertEqual(s.caption, "read_pane · running")
        XCTAssertEqual(s.line, "Checking the pane")
    }

    func testRunningToolWithoutAgentTextSaysWorking() {
        let s = make(.live, .thinking, [tool("read_pane", .running)])
        XCTAssertEqual(s.caption, "read_pane · running")
        XCTAssertEqual(s.line, "Working…")
    }

    func testToolAwaitingApproval() {
        let s = make(.live, .thinking, [agent("Sending"), tool("send_keys", .awaitingApproval)], reviewing: "t-send_keys")
        XCTAssertEqual(s.caption, "send_keys · needs approval")
        XCTAssertEqual(s.line, "Tap to review")
        XCTAssertEqual(s.reviewTargetID, "t-send_keys", "tapping the bar goes to the card")
    }

    func testACallAwaitingApprovalOutranksWhatTheAgentSaidAfterIt() {
        let s = make(
            .live, .speaking, [tool("run_command", .awaitingApproval), agent("I need you to approve that.")],
            reviewing: "t-run_command"
        )
        XCTAssertEqual(s.caption, "run_command · needs approval")
        XCTAssertEqual(s.line, "Tap to review")
        XCTAssertEqual(s.reviewTargetID, "t-run_command")
    }

    func testOnlyACallAwaitingApprovalIsAReviewTarget() {
        XCTAssertNil(make(.live, .thinking, [tool("read_pane", .running)]).reviewTargetID)
        XCTAssertNil(make(.live, .listening, [tool("send_keys", .denied)]).reviewTargetID)
        XCTAssertNil(
            make(.ended(reason: nil), .listening, [tool("send_keys", .awaitingApproval)], reviewing: "t-send_keys").reviewTargetID
        )
        XCTAssertNil(make(.live, .listening, [tool("send_keys", .done)], reviewing: "t-send_keys").reviewTargetID)
    }

    /// "Tap to review" goes to the request under review, the one the terminal highlights, not the newest.
    func testTheReviewTargetIsTheRequestUnderReview() {
        let transcript = [tool("send_keys", .awaitingApproval), tool("run_command", .awaitingApproval)]
        XCTAssertEqual(make(.live, .listening, transcript, reviewing: "t-send_keys").reviewTargetID, "t-send_keys")
        XCTAssertEqual(make(.live, .listening, transcript, reviewing: "t-send_keys").caption, "send_keys · needs approval")
        XCTAssertNil(make(.live, .listening, transcript).reviewTargetID, "a record without a request has nothing to review")
    }

    func testAnApprovedCallThatIsRunningDoesNotNeedApproval() {
        let s = make(.live, .thinking, [agent("Running it"), tool("run_command", .awaitingApproval)], running: ["t-run_command"])
        XCTAssertEqual(s.caption, "run_command · running")
        XCTAssertEqual(s.line, "Running it")
        XCTAssertNil(s.reviewTargetID)
    }

    func testDoneToolWithinLastThreeItemsShowsSummary() {
        let s = make(.live, .listening, [tool("read_pane", .done, summary: "pane: \"%3\""), agent("Done"), agent("Anything else?", id: "b")])
        XCTAssertEqual(s.caption, "read_pane · pane: \"%3\"")
        XCTAssertEqual(s.line, "Anything else?")
    }

    func testDoneToolOlderThanThreeItemsHasNoCaption() {
        let s = make(.live, .listening, [
            tool("read_pane", .done, summary: "x"), agent("a1", id: "1"), agent("a2", id: "2"), agent("a3", id: "3"),
        ])
        XCTAssertNil(s.caption)
        XCTAssertEqual(s.line, "a3")
    }

    func testLongToolSummaryIsTruncated() {
        let long = String(repeating: "x", count: 80)
        let s = make(.live, .listening, [tool("t", .done, summary: long)])
        XCTAssertEqual(s.caption, "t · " + String(repeating: "x", count: 59) + "…")
    }

    func testActivityFallbacks() {
        XCTAssertEqual(make(.live, .listening), AgentDockSummary(caption: nil, line: "Listening"))
        XCTAssertEqual(make(.live, .thinking).line, "Thinking…")
        XCTAssertEqual(make(.live, .speaking).line, "Speaking")
    }

    func testLastAgentTextWins() {
        XCTAssertEqual(make(.live, .speaking, [agent("one", id: "1"), .user(id: "u", text: "q"), agent("two", id: "2")]).line, "two")
    }

    func testLongTextCollapsesToFirstLine() {
        let s = make(.live, .speaking, [agent("  First line  \nsecond\nthird")])
        XCTAssertEqual(s.line, "First line")
    }

    func testEmptyFirstLineFallsThrough() {
        XCTAssertEqual(make(.live, .thinking, [agent("\nbody")]).line, "Thinking…")
    }

    func testFailedToolIsLastShowsFailedCaption() {
        let s = make(.live, .thinking, [agent("Reading"), tool("read_pane", .failed("timed out"), summary: "lines: 40")])
        XCTAssertEqual(s.caption, "read_pane · failed")
        XCTAssertEqual(s.line, "Reading")
    }

    func testDeniedToolIsLastShowsDeniedCaption() {
        let s = make(.live, .listening, [tool("send_keys", .denied)])
        XCTAssertEqual(s.caption, "send_keys · denied")
        XCTAssertEqual(s.line, "Listening")
    }

    func testEmptyToolSummaryShowsBareName() {
        XCTAssertEqual(make(.live, .listening, [tool("list_servers", .done)]).caption, "list_servers")
    }

    func testMultiLineToolSummaryCollapsesToFirstLine() {
        let s = make(.live, .listening, [tool("run_command", .done, summary: "command: \"make\"\nmore")])
        XCTAssertEqual(s.caption, "run_command · command: \"make\"")
    }

    func testStreamingAgentTextShows() {
        let s = make(.live, .speaking, [.user(id: "u", text: "q"), .agent(id: "a", text: "Partial ans", isFinal: false)])
        XCTAssertEqual(s.line, "Partial ans")
    }

    func testIdleFallsBackToActivity() {
        XCTAssertEqual(make(.idle, .listening), AgentDockSummary(caption: nil, line: "Listening"))
    }

    func testTranscriptEndingInUserMessageShowsActivity() {
        XCTAssertEqual(make(.live, .thinking, [agent("Earlier answer"), .user(id: "u", text: "next?")]).line, "Thinking…")
    }

    func testRunningToolAfterUserMessageSaysWorking() {
        let s = make(.live, .thinking, [agent("Earlier answer"), .user(id: "u", text: "why?"), tool("read_pane", .running)])
        XCTAssertEqual(s.line, "Working…")
    }
}

final class AgentDockVisibilityTests: XCTestCase {
    func testIsShownTable() {
        let ended = AgentPhase.ended(reason: nil)
        let failed = AgentPhase.failed(message: "Connection lost")
        // Always, as Home's bar is, except under the voice screen or once swiped away during a conversation.
        let cases: [(AgentPhase, AgentPresentation, Bool)] = [
            (.idle, .hidden, true), (.idle, .docked, true), (.idle, .expanded, true), (.idle, .voice, true),
            (ended, .docked, true), (ended, .expanded, true), (ended, .hidden, true), (ended, .voice, true),
            (failed, .docked, true), (failed, .expanded, true), (failed, .hidden, true), (failed, .voice, true),
            (.live, .docked, true), (.live, .expanded, true), (.live, .hidden, false), (.live, .voice, false),
            (.connecting, .docked, true), (.connecting, .expanded, true), (.connecting, .hidden, false),
            (.connecting, .voice, false),
        ]
        for (phase, presentation, expected) in cases {
            XCTAssertEqual(
                AgentDockView.isShown(phase: phase, presentation: presentation),
                expected,
                "\(phase) under \(presentation)")
        }
    }

    func testTheBarWaitsWithItsPlaceholderOnceAConversationIsOver() {
        let ended = AgentPhase.ended(reason: nil)
        XCTAssertTrue(AgentDockView.showsPlaceholder(phase: .idle, presentation: .hidden))
        XCTAssertFalse(AgentDockView.showsPlaceholder(phase: ended, presentation: .docked), "the end line shows first")
        XCTAssertTrue(AgentDockView.showsPlaceholder(phase: ended, presentation: .hidden))
        XCTAssertFalse(AgentDockView.showsPlaceholder(phase: .live, presentation: .hidden))
        XCTAssertFalse(AgentDockView.showsPlaceholder(phase: .connecting, presentation: .docked))
    }

    // MARK: The caption line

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

    /// A call pausing the microphone says so first, over the off-screen chip and the caption.
    func testCaptionLinePausedForACallComesFirst() {
        XCTAssertEqual(
            AgentDockCaptionLine.make(isPausedForCall: true, offscreen: Self.offscreen, caption: "Reading"),
            .pausedForCall)
        XCTAssertEqual(
            AgentDockCaptionLine.make(isPausedForCall: false, offscreen: Self.offscreen, caption: "Reading"),
            .offscreen(Self.offscreen))
        XCTAssertEqual(AgentDockCaptionLine.make(isPausedForCall: false, offscreen: nil, caption: "Reading"), .caption("Reading"))
        XCTAssertEqual(AgentDockCaptionLine.make(isPausedForCall: false, offscreen: nil, caption: nil), .none)
    }

    /// VoiceOver's label says "Tap to resume" while paused, so activating the dock resumes; otherwise it expands.
    func testActivatingTheDockResumesOnlyWhilePausedForACall() {
        XCTAssertEqual(AgentDockCaptionLine.pausedForCall.activation, .resume)
        XCTAssertEqual(AgentDockCaptionLine.offscreen(Self.offscreen).activation, .expand)
        XCTAssertEqual(AgentDockCaptionLine.caption("Reading").activation, .expand)
        XCTAssertEqual(AgentDockCaptionLine.none.activation, .expand)
    }

    @MainActor func testPausedForACallFollowsTheInterruptionBanner() {
        XCTAssertTrue(AgentDockCaptionLine.isPausedForCall(banner: AgentAudioCoordinator.interruptedBanner))
        XCTAssertFalse(AgentDockCaptionLine.isPausedForCall(banner: AgentAudioCoordinator.microphoneDeniedBanner))
        XCTAssertFalse(AgentDockCaptionLine.isPausedForCall(banner: nil))
    }
}
