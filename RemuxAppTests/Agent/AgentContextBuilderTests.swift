import XCTest
@testable import Remux

final class AgentContextBuilderTests: XCTestCase {
    private let logs = AgentContextSnapshot(
        screen: "terminal",
        server: "mac-mini",
        session: "logs",
        window: "2:server",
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
            "remux_window": "2:server",
            "remux_pane": "%4",
            "remux_pane_command": "node",
            "remux_pane_path": "~/svc/api",
        ])
    }

    func testContextUpdateNilWhenUnchanged() {
        XCTAssertNil(AgentContextBuilder.contextUpdate(from: logs, to: logs))
    }

    func testContextUpdateDescribesSessionSwitch() {
        let home = AgentContextSnapshot(screen: "home")

        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: home, to: logs),
            "User switched to session logs on mac-mini, window 2:server, pane %4 running node in ~/svc/api."
        )
        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: nil, to: logs),
            "User switched to session logs on mac-mini, window 2:server, pane %4 running node in ~/svc/api."
        )
    }

    func testContextUpdateDescribesMoveWithinSession() {
        var moved = logs
        moved.window = "3:tests"
        moved.pane = "%7"
        moved.paneCommand = nil
        moved.panePath = nil

        XCTAssertEqual(
            AgentContextBuilder.contextUpdate(from: logs, to: moved),
            "User moved to window 3:tests, pane %7 in session logs on mac-mini."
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
