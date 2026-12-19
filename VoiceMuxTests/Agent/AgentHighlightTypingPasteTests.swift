import XCTest
@testable import VoiceMux

private struct PassThroughRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

/// The typing indicator for a long paste: `AgentHighlightModel` keeps a running `type_text` outlined, with its typing
/// flag, for as long as the paste runs, and drops it when the paste ends. Replaces the retired UI test
/// AgentUITests.testTypingIndicatorCoversWholePaste (its indicator drawing from `isTyping` is view code).
@MainActor
final class AgentHighlightTypingPasteTests: XCTestCase {
    private let tracker = AgentActivityTracker()
    private let clock = ManualClock()
    private var model: AgentHighlightModel!
    private var coordinator: AgentApprovalCoordinator!

    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "init", backend: .tmux,
        windows: [AgentWindowSummary(id: "@1", index: 1, name: "shell", active: true)],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true)]
    ))

    override func setUp() async throws {
        let (session, _) = makeSession(script: AgentScript(steps: [.init(on: .start, emit: [.phase(.live)])]))
        let control = FakeVoiceMuxAppControl()
        control.screenValue = Self.screen
        let center = AgentApprovalCenter()
        let router = VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(), approvals: center, redactor: PassThroughRedactor()
        )
        coordinator = AgentApprovalCoordinator(center: center, router: router, session: session, clock: clock)
        model = AgentHighlightModel(
            tracker: tracker, approvals: coordinator, screen: { Self.screen }, clock: clock, linger: .zero
        )
    }

    /// Replaces the retired UI test AgentUITests.testTypingIndicatorCoversWholePaste.
    func testTheTypingFlagHoldsForAWholePasteAndGoesAtItsEnd() async {
        let target = AgentActionTarget(
            server: "mac-mini", session: "init", window: "@1", pane: "%3", paneCommand: nil, panePath: nil
        )
        tracker.begin(callID: "a1", tool: "type_text", verb: "typing", target: target)

        // A paste of several seconds: well past the outline's minimum, still running.
        clock.advance(by: .seconds(5))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(
            model.highlights.filter(\.isTyping).map(\.id), ["action:a1"], "the indicator went before the paste finished"
        )

        tracker.end(callID: "a1", succeeded: true)
        clock.advance(by: .seconds(1))
        let gone = await agentWaitUntil { self.model.highlights.isEmpty }
        XCTAssertTrue(gone, "the indicator outlived the paste: \(model.highlights.map(\.id))")
    }
}
