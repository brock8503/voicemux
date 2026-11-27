import XCTest
@testable import VoiceMux

/// How highlights become outlines and chips on the terminal (plan 13 Task 3).
@MainActor final class AgentOutlineTests: XCTestCase {
    func testACoveredTargetIsStillOutlined() {
        let full = CGRect(x: 0, y: 0, width: 400, height: 800)
        let visible = CGRect(x: 0, y: 0, width: 400, height: 400)
        XCTAssertEqual(
            AgentHighlightOverlay.shownFrame(CGRect(x: 0, y: 300, width: 400, height: 300), visible: visible, full: full),
            CGRect(x: 0, y: 300, width: 400, height: 100)
        )
        XCTAssertEqual(
            AgentHighlightOverlay.shownFrame(CGRect(x: 0, y: 500, width: 400, height: 200), visible: visible, full: full),
            CGRect(x: 0, y: 500, width: 400, height: 200)
        )
        XCTAssertNil(AgentHighlightOverlay.shownFrame(CGRect(x: 0, y: 900, width: 10, height: 10), visible: visible, full: full))
    }

    func testOutlinesStopAtTheDrawersTopEdge() {
        let size = CGSize(width: 400, height: 800)
        XCTAssertEqual(
            AgentHighlightOverlay.visibleBounds(size: size, globalMinY: 100, drawerTop: nil),
            CGRect(origin: .zero, size: size)
        )
        XCTAssertEqual(
            AgentHighlightOverlay.visibleBounds(size: size, globalMinY: 100, drawerTop: 500),
            CGRect(x: 0, y: 0, width: 400, height: 400)
        )
        XCTAssertEqual(AgentHighlightOverlay.visibleBounds(size: size, globalMinY: 100, drawerTop: 50).height, 0)
        XCTAssertEqual(AgentHighlightOverlay.visibleBounds(size: size, globalMinY: 100, drawerTop: 2000).height, 800)
    }

    private func action(
        _ id: String, _ target: AgentApprovalTarget?, verb: String = "reading", windowKey: String? = nil
    ) -> AgentHighlight {
        AgentHighlight(
            id: AgentHighlight.actionID(id), target: target, style: .action, label: verb, verb: verb,
            session: "init", windowKey: windowKey
        )
    }

    private func approval(_ id: String, _ target: AgentApprovalTarget) -> AgentHighlight {
        AgentHighlight(id: AgentHighlight.approvalID(id), target: target, style: .approval, label: AgentHighlight.approvalLabel)
    }

    func testOneOutlinePerPaneWithTheNewestVerb() {
        let outlines = AgentOutline.outlines(
            for: [action("a1", .pane("%3")), action("a2", .pane("%5")), action("a3", .pane("%3"), verb: "typing")],
            regions: [:]
        )
        XCTAssertEqual(outlines.map(\.place), [.pane("%3"), .pane("%5")])
        XCTAssertEqual(outlines.map(\.highlight.verb), ["typing", "reading"])
    }

    func testAnApprovalWinsItsPlace() {
        let surface = UUID()
        let outlines = AgentOutline.outlines(
            for: [approval("t1", .pane("%3")), action("a1", .pane("%3"), verb: "typing")],
            regions: ["approval:t1": .pane(surface)]
        )
        XCTAssertEqual(outlines.count, 1)
        XCTAssertEqual(outlines.first?.highlight.style, .approval)
        XCTAssertEqual(outlines.first?.accessibilityIdentifier, "agent.highlight")
    }

    func testAnApprovalInAnotherWindowSharesTheTabWithAWindowAction() {
        let outlines = AgentOutline.outlines(
            for: [action("a1", .window("@1"), verb: "renamed", windowKey: "1"), approval("t1", .pane("%7"))],
            regions: ["approval:t1": .otherWindow]
        )
        XCTAssertEqual(outlines.map(\.place), [.windowTab])
        XCTAssertEqual(outlines.first?.highlight.style, .approval, "the approval wins the windows button")
    }

    func testAnActionOnNoPaneOrWindowDrawsNothing() {
        XCTAssertEqual(AgentOutline.outlines(for: [action("a1", nil, verb: "new window")], regions: [:]), [])
    }

    func testAnApprovalTheTerminalCantPlaceDrawsNothing() {
        XCTAssertEqual(AgentOutline.outlines(for: [approval("t1", .pane("%3"))], regions: [:]), [])
    }

    func testIdentifiersNameThePaneOrTheWindowIndex() {
        let outlines = AgentOutline.outlines(
            for: [action("a1", .pane("%4")), action("a2", .window("@2"), verb: "focused", windowKey: "3")],
            regions: [:]
        )
        XCTAssertEqual(outlines.map(\.accessibilityIdentifier), ["agent.highlight.pane.%4", "agent.highlight.window.3"])
    }

    // MARK: The off-screen chip

    private static let shown = AgentTerminalState(
        server: "mac-mini", session: "init", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 1, name: "shell", active: true),
            AgentWindowSummary(id: "@3", index: 3, name: "logs", active: false),
        ],
        focusedWindow: "@1", focusedPane: "%1", panes: []
    )

    private func text(_ verb: String, server: String? = "mac-mini", session: String = "init", window: String?, pane: String?) -> String {
        AgentOffscreenActivity.text(
            verb: verb,
            target: AgentActionTarget(server: server, session: session, window: window, pane: pane, paneCommand: nil, panePath: nil),
            shown: Self.shown
        )
    }

    func testChipNamesThePaneAndItsWindow() {
        XCTAssertEqual(text("reading", window: "@3", pane: "%4"), "Agent is reading pane %4 in 3:logs")
        XCTAssertEqual(text("typing", window: "@3", pane: "%4"), "Agent is typing in pane %4 in 3:logs")
        XCTAssertEqual(text("split", window: "@3", pane: "%4"), "Agent split pane %4 in 3:logs")
    }

    func testChipNamesAWindow() {
        XCTAssertEqual(text("renamed", window: "@3", pane: nil), "Agent renamed window 3:logs")
    }

    func testChipNamesAnotherSessionOrServer() {
        XCTAssertEqual(text("reading", session: "logs", window: "@9", pane: "%4"), "Agent is reading pane %4 in session logs")
        XCTAssertEqual(
            text("running", server: "build-box", window: "@1", pane: "%1"),
            "Agent is running in pane %1 in session init on build-box"
        )
        XCTAssertEqual(text("new window", session: "logs", window: nil, pane: nil), "Agent opened a new window in session logs")
        XCTAssertEqual(text("ending session", session: "logs", window: nil, pane: nil), "Agent is ending session logs")
    }

    /// A window in a session not on screen is named from what the action knew of it, else the pane or the
    /// session say where: never its tmux id.
    func testChipNeverShowsARawWindowID() {
        func text(_ verb: String, session: String, window: String?, pane: String?, index: Int? = nil, name: String? = nil) -> String {
            AgentOffscreenActivity.text(
                verb: verb,
                target: AgentActionTarget(
                    server: "mac-mini", session: session, window: window, pane: pane, paneCommand: nil, panePath: nil,
                    windowIndex: index, windowName: name
                ),
                shown: Self.shown
            )
        }
        XCTAssertEqual(text("renamed", session: "logs", window: "@9", pane: nil, index: 2, name: "api"), "Agent renamed window 2:api in session logs")
        XCTAssertEqual(text("renamed", session: "logs", window: "@9", pane: nil, name: "api"), "Agent renamed window api in session logs")
        XCTAssertEqual(text("renamed", session: "logs", window: "@9", pane: nil, index: 2), "Agent renamed window 2 in session logs")
        XCTAssertEqual(text("renamed", session: "logs", window: "@9", pane: nil), "Agent renamed in session logs")
        XCTAssertEqual(text("typing", session: "logs", window: "@9", pane: "%4"), "Agent is typing in pane %4 in session logs")
        // In the session on screen, a window it doesn't list.
        XCTAssertEqual(text("renamed", session: "init", window: "@9", pane: nil), "Agent renamed in session init")
        XCTAssertEqual(text("renamed", session: "init", window: "@9", pane: nil, index: 7, name: "new"), "Agent renamed window 7:new")
        for result in [
            text("renamed", session: "logs", window: "@9", pane: nil),
            text("renamed", session: "init", window: "@9", pane: nil),
            text("reading", session: "init", window: "@9", pane: "%4"),
        ] {
            XCTAssertFalse(result.contains("@"), result)
        }
    }

    // MARK: Jumping from the chip

    private func activity(
        _ tool: String, verb: String = "reading", server: String?, session: String, window: String?, pane: String?
    ) -> AgentOffscreenActivity {
        AgentOffscreenActivity(
            action: AgentAction(
                id: "a1", tool: tool, verb: verb,
                target: AgentActionTarget(server: server, session: session, window: window, pane: pane, paneCommand: nil, panePath: nil),
                startedAt: ContinuousClock.now
            ),
            shown: Self.shown
        )
    }

    private func control() -> FakeVoiceMuxAppControl {
        let control = FakeVoiceMuxAppControl()
        control.screenValue = .terminal(Self.shown)
        return control
    }

    func testJumpToAnotherSessionOpensItOnItsOwnServer() async {
        let fake = control()
        let other = activity("read_pane", server: "build-box", session: "logs", window: "@9", pane: "%4")
        XCTAssertTrue(other.canJump)
        await AgentOffscreenActivity.show(other, control: fake)
        XCTAssertEqual(fake.calls, ["openSession(build-box, logs)", "focusPane(%4)"])
    }

    func testASecondJumpWhileOneIsInFlightIsIgnored() async {
        let fake = control()
        var release: CheckedContinuation<Void, Never>?
        fake.openSessionGate = { await withCheckedContinuation { release = $0 } }
        let other = activity("read_pane", server: "build-box", session: "logs", window: "@9", pane: "%4")
        let first = Task { @MainActor in await AgentOffscreenActivity.show(other, control: fake) }
        while release == nil { await Task.yield() }
        await AgentOffscreenActivity.show(other, control: fake)
        XCTAssertEqual(fake.calls, ["openSession(build-box, logs)"], "the second tap is dropped while the first connects")
        release?.resume()
        await first.value
        XCTAssertEqual(fake.calls, ["openSession(build-box, logs)", "focusPane(%4)"])
        fake.openSessionGate = nil
        await AgentOffscreenActivity.show(other, control: fake)
        XCTAssertEqual(fake.calls.count, 4, "a finished jump no longer blocks the next")
    }

    func testJumpToAnotherSessionOnTheShownServer() async {
        let fake = control()
        await AgentOffscreenActivity.show(activity("rename_window", verb: "renamed", server: "mac-mini", session: "logs", window: "@9", pane: nil), control: fake)
        XCTAssertEqual(fake.calls, ["openSession(mac-mini, logs)", "focusWindow(@9)"])
    }

    func testJumpWithinTheShownSessionOnlyFocuses() async {
        let fake = control()
        await AgentOffscreenActivity.show(activity("read_pane", server: "mac-mini", session: "init", window: "@3", pane: "%4"), control: fake)
        XCTAssertEqual(fake.calls, ["focusPane(%4)"])
    }

    func testNoJumpWithoutTheActionsServer() async {
        let fake = control()
        let fromHome = activity("switch_session", verb: "focused", server: nil, session: "logs", window: nil, pane: nil)
        XCTAssertFalse(fromHome.canJump, "a same-named session on the shown server may be someone else's")
        await AgentOffscreenActivity.show(fromHome, control: fake)
        XCTAssertEqual(fake.calls, [])
    }

    func testNoJumpToWhatTheActionEnds() async {
        let fake = control()
        for (tool, verb) in [("kill_session", "ending session"), ("close_window", "closing"), ("close_pane", "closing")] {
            let ending = activity(tool, verb: verb, server: "mac-mini", session: "logs", window: "@9", pane: tool == "close_pane" ? "%4" : nil)
            XCTAssertFalse(ending.canJump, tool)
            await AgentOffscreenActivity.show(ending, control: fake)
        }
        XCTAssertEqual(fake.calls, [], "jumping would reconnect or show what is going away")
    }
}
