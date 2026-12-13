import XCTest
@testable import VoiceMux

/// focus_window and focus_pane return the screen state with the switch in it. tmux tells the app about a switch
/// after the command's round trip, and the live pass (2026-12-13) found both answering with the window from before:
/// asked for window 1, focus_window said @2 was still focused.
@MainActor
final class AgentFocusResultTests: XCTestCase {
    private let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
    private var fixtures: [RootModelFixture] = []

    private func makeControl() async throws -> VoiceMuxAppControl {
        let fixture = makeRootModelFixture(
            servers: [server],
            tmuxTransport: { name in
                var tmux = SimulatedTmuxServer(windows: [
                    .init(id: 0, index: 1, name: "editor", panes: [0, 2]),
                    .init(id: 1, index: 2, name: "logs", panes: [1])
                ])
                tmux.sessionName = name
                return SimulatedTmuxControlTransport(server: tmux)
            },
            tmuxSessions: ["main"]
        )
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        fixtures.append(fixture)
        let control = VoiceMuxAppControl(model: fixture.model, loadShortcuts: { [] })
        try await control.openSession(server: "Build Host", session: "main")
        return control
    }

    private func call(_ name: String, _ json: String, _ control: VoiceMuxAppControl) async throws -> AgentToolOutput {
        let tool = try XCTUnwrap(VoiceMuxToolCatalog.all(fullControl: true).first { $0.name == name })
        return try await tool.handler(try AgentToolArguments(Data(json.utf8)), control)
    }

    func testFocusWindowAnswersWithTheWindowItFocused() async throws {
        let control = try await makeControl()
        guard case .terminal(let before) = control.screen else { return XCTFail("no terminal: \(control.screen)") }
        XCTAssertEqual(before.focusedWindow, "@0")

        let output = try await call("focus_window", #"{"window":"logs"}"#, control)

        XCTAssertEqual(output.object["focusedWindow"], .string("@1"), "\(output.object)")
        XCTAssertEqual(output.object["focusedPane"], .string("%1"), "\(output.object)")
    }

    func testFocusPaneAnswersWithThePaneItFocused() async throws {
        let control = try await makeControl()
        guard case .terminal(let before) = control.screen else { return XCTFail("no terminal: \(control.screen)") }
        let other = try XCTUnwrap(before.panes.first { $0.window == "@0" && !$0.active }?.id)

        let output = try await call("focus_pane", #"{"pane":"\#(other)"}"#, control)

        XCTAssertEqual(output.object["focusedPane"], .string(other), "\(output.object)")
    }
}
