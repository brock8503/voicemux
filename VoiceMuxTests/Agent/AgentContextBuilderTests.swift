import XCTest
@testable import VoiceMux

final class AgentContextBuilderTests: XCTestCase {
    private let logs = AgentContextSnapshot(
        screen: "terminal",
        server: "mac-mini",
        session: "logs",
        window: "server",
        pane: "%4",
        paneCommand: "node",
        panePath: "~/svc/api"
    )

    func testDynamicVariablesOmitNilFields() {
        let snapshot = AgentContextSnapshot(screen: "terminal", server: "mac-mini", session: "logs")

        XCTAssertEqual(AgentContextBuilder.dynamicVariables(from: snapshot), [
            "remux_screen": "terminal",
            "remux_server": "mac-mini",
            "remux_session": "logs",
        ])
    }

    func testDynamicVariablesIncludeEveryField() {
        XCTAssertEqual(AgentContextBuilder.dynamicVariables(from: logs), [
            "remux_screen": "terminal",
            "remux_server": "mac-mini",
            "remux_session": "logs",
            "remux_window": "server",
            "remux_pane": "%4",
            "remux_pane_command": "node",
            "remux_pane_path": "~/svc/api",
        ])
    }

    /// The agent is told window names, paths and commands as it is by its tools, which scrub them: a secret in
    /// one never reaches it this way either.
    func testSecretsInTheScreenAreScrubbedBeforeTheAgentIsTold() {
        let token = "ghp_" + String(repeating: "a", count: 36)
        let secret = AgentContextSnapshot(
            screen: "terminal", server: "mac-mini", session: "deploy",
            window: "deploy GITHUB_TOKEN=\(token)", pane: "%1", paneCommand: "node", panePath: "~/keys/\(token)"
        )

        let variables = AgentContextBuilder.dynamicVariables(from: secret)
        XCTAssertFalse(variables.values.contains { $0.contains(token) }, "\(variables)")
        XCTAssertEqual(variables["remux_window"], "deploy GITHUB_TOKEN=[redacted]")
        let update = try? XCTUnwrap(AgentContextBuilder.contextUpdate(from: logs, to: secret))
        XCTAssertFalse(update?.contains(token) ?? true, update ?? "no update")
    }

    func testContextUpdateNilWhenUnchanged() {
        XCTAssertNil(AgentContextBuilder.contextUpdate(from: logs, to: logs))
    }

    func testContextUpdateDescribesSessionSwitch() {
        let home = AgentContextSnapshot(screen: "home")

        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: home, to: logs),
            "User switched to session logs on mac-mini, window server, pane %4 running node in ~/svc/api."
        )
        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: nil, to: logs),
            "User switched to session logs on mac-mini, window server, pane %4 running node in ~/svc/api."
        )
    }

    func testContextUpdateDescribesMoveWithinSession() {
        var moved = logs
        moved.window = "tests"
        moved.pane = "%7"
        moved.paneCommand = nil
        moved.panePath = nil

        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: logs, to: moved),
            "User moved to window tests, pane %7 in session logs on mac-mini."
        )
    }

    func testContextUpdateDescribesCommandChangeInSamePane() {
        var changed = logs
        changed.paneCommand = "vim"

        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: logs, to: changed),
            "User is in pane %4 running vim in ~/svc/api in session logs on mac-mini."
        )
    }

    func testContextUpdateDescribesReturnHome() {
        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: logs, to: AgentContextSnapshot(screen: "home")),
            "User went back to the home screen."
        )
    }
}
