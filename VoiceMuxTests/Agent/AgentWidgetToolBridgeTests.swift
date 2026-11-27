#if DEBUG
import XCTest
@_spi(Experimental) import ElevenLabsWidget
import ElevenLabs
@testable import VoiceMux

@MainActor
final class AgentWidgetToolBridgeTests: XCTestCase {
    private func makeBridge() -> (AgentWidgetToolBridge, FakeVoiceMuxAppControl, AgentApprovalCenter) {
        let control = FakeVoiceMuxAppControl()
        control.screenValue = .terminal(AgentTerminalState(
            server: "mac-mini", session: "work", backend: .tmux,
            windows: [AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true)],
            focusedWindow: "@1", focusedPane: "%3",
            panes: [AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true)]))
        let approvals = AgentApprovalCenter()
        let router = VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(), approvals: approvals, redactor: AgentSecretRedactor())
        return (AgentWidgetToolBridge(router: router, conversation: { 1 }), control, approvals)
    }

    private func event(
        _ name: String, _ json: String = "{}", id: String = "call-1", expectsResponse: Bool = true
    ) -> ClientToolCallEvent {
        ClientToolCallEvent(
            toolName: name, toolCallId: id, parametersData: Data(json.utf8), eventId: 1, expectsResponse: expectsResponse)
    }

    func testResultReplyBecomesSuccessEvent() async {
        let (bridge, control, _) = makeBridge()
        control.paneText = AgentPaneText(pane: "%3", text: "ok", truncated: false)
        let result = await bridge.handle(event("read_pane", #"{"lines":40}"#))
        XCTAssertEqual(result.toolCallId, "call-1")
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.result, #"{"pane":"%3","text":"ok","truncated":false}"#)
    }

    func testFailureBecomesErrorEvent() async {
        let (bridge, _, _) = makeBridge()
        let result = await bridge.handle(event("no_such_tool"))
        XCTAssertEqual(result.toolCallId, "call-1")
        XCTAssertTrue(result.isError)
        XCTAssertNil(result.errorType)
    }

    func testBridgeDeniesApprovalRequiringTools() async {
        let (bridge, control, approvals) = makeBridge()
        let result = await bridge.handle(event("type_text", #"{"text":"rm -rf build"}"#, id: "c7"))
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.result, "Approvals are not available in the reference widget.")
        XCTAssertEqual(result.errorType, .userRejected)
        XCTAssertEqual(result.toolCallId, "c7")
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertFalse(control.calls.contains { $0.hasPrefix("type") })
    }

    func testCallThatDoesNotExpectResponseStillRunsAndMapsResult() async {
        let (bridge, control, _) = makeBridge()
        control.paneText = AgentPaneText(pane: "%3", text: "ok", truncated: false)
        let result = await bridge.handle(event("read_pane", #"{"lines":10}"#, expectsResponse: false))
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.toolCallId, "call-1")
        XCTAssertEqual(control.calls, ["readPane(nil, lines: 10)"])
    }

    // MARK: Root model

    /// No VoiceMux conversation runs while the widget is on, so the router's own conversation source says none
    /// is current; the widget's calls go under the widget's session instead.
    func testWidgetCallsRunThroughTheRootModelsRouterWithNoVoiceMuxConversation() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey) }
        let fixture = makeRootModelFixture(servers: [
            SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder"),
        ])
        await fixture.model.load()
        await fixture.model.setUsesSDKWidget(true)
        XCTAssertNotEqual(fixture.model.agent.phase, .live)

        let result = await fixture.model.agentWidgetToolBridge.handle(event("list_servers"))

        XCTAssertFalse(result.isError, result.result)
        XCTAssertTrue(result.result.contains("Build Host"), result.result)
    }

    func testWidgetCallsAreRefusedOnceTheWidgetIsOff() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey) }
        let fixture = makeRootModelFixture(servers: [])
        await fixture.model.load()
        await fixture.model.setUsesSDKWidget(false)

        let result = await fixture.model.agentWidgetToolBridge.handle(event("list_servers"))

        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.result, VoiceMuxToolRouter.conversationEndedMessage)
    }

    func testEachTimeTheWidgetIsTurnedOnIsANewSession() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey) }
        let fixture = makeRootModelFixture(servers: [])
        await fixture.model.load()
        await fixture.model.setUsesSDKWidget(true)
        let first = fixture.model.agentWidgetSession
        await fixture.model.setUsesSDKWidget(false)
        XCTAssertEqual(fixture.model.agentWidgetSession, VoiceMuxToolRouter.noConversation)
        await fixture.model.setUsesSDKWidget(true)
        XCTAssertNotEqual(fixture.model.agentWidgetSession, first)
        XCTAssertNotEqual(fixture.model.agentWidgetSession, VoiceMuxToolRouter.noConversation)
        await fixture.model.setUsesSDKWidget(false)
    }

    func testUserRejectedFailureKeepsUserRejectedErrorType() {
        let result = AgentWidgetToolBridge.resultEvent(
            callID: "c9", reply: .failure(message: "The user declined type_text.", userRejected: true))
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.result, "The user declined type_text.")
        XCTAssertEqual(result.errorType, .userRejected)
        XCTAssertEqual(result.toolCallId, "c9")
    }
}
#endif
