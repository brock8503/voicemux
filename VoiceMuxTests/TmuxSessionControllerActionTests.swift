import Foundation
import XCTest

@testable import VoiceMux

/// What tmux's exit does to the controller, and where tmux would split a command at a `;`. Pins them ahead of
/// breaking up `handleAction` and `containsCommandSeparator`.
@MainActor
final class TmuxSessionControllerActionTests: TmuxControllerTestCase {
    /// A bare `%exit` detaches as the server's exit with no detail, and fails the tracked input still waiting.
    func testAnExitDetachesAndFailsWhatWasWaiting() async throws {
        try await assertExit("%exit\n", ends: .detached(.serverExited(nil)))
    }

    /// tmux's reason for the exit is kept as its detail.
    func testAnExitKeepsTmuxsReason() async throws {
        try await assertExit("%exit detached\n", ends: .detached(.serverExited("detached")))
    }

    func testWhereTmuxSplitsACommand() {
        let cases: [(String, Bool)] = [
            ("list-sessions", false),
            ("list-sessions ; kill-server", true),
            ("a;b", true),
            ("display -p 'a;b'", false),
            ("display -p \"a;b\"", false),
            ("display -p a\\;b", false),
            ("display -p 'a\\';b", true),
            ("display -p \"a\\\";b\"", false),
            ("display -p \"a'\";b", true),
            ("display -p 'a\"';b", true),
            ("display -p \\\\;b", true),
            ("display -p 'unclosed;b", false),
            ("", false),
            (";", true)
        ]
        for (command, splits) in cases {
            XCTAssertEqual(TmuxSessionController.containsCommandSeparator(command), splits, command)
        }
    }

    /// A topology without a pane tells main the pane is gone, before the topology itself.
    func testATopologyWithoutAPaneTellsMainItWasRemovedFirst() async throws {
        let events = ExitStates()
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onPaneRemoved = { events.append("removed \($0.rawValue)") }
        callbacks.onTopology = { events.append("topology panes=\($0.panes.map(\.id.rawValue))") }
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: callbacks
        )
        await settle { !events.values.isEmpty }
        let before = events.values.count
        var commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data("%window-close @9\n".utf8))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings().map { $0.prefix { $0 != " " } }, ["list-windows"])
        let twoPanes = Self.windowRecord(
            id: 0, active: true, paneID: 0, layout: "1c1b,83x44,0,0{41x44,0,0,0,41x44,42,0,1}",
            visibleLayout: "b7dd,83x44,0,0,0", name: "window-0"
        )
        harness.controller.pump(Data(responseBlock(commandNumber: &commandNumber, body: twoPanes).utf8))
        await drain(harness.controller)
        await settle { events.values.count >= before + 2 }
        XCTAssertEqual(Array(events.values.dropFirst(before)), ["removed 2", "topology panes=[0, 1]"])
    }

    /// Lets main run until `condition` holds, for a second at most.
    private func settle(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(1)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func assertExit(_ exit: String, ends state: TmuxSessionController.SessionState) async throws {
        let expected = "\(state)"
        let states = ExitStates()
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onState = { state in states.append("\(state)") }
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: callbacks
        )
        let completed = expectation(description: "tracked input completed")
        let results = ExitStates()
        XCTAssertTrue(harness.controller.sendTrackedInput(paneID: 0, Data("x".utf8), completion: { succeeded in
            results.append("\(succeeded)")
            completed.fulfill()
        }))
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()
        harness.controller.pump(Data(exit.utf8))
        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(results.values, ["false"])
        let deadline = Date().addingTimeInterval(1)
        while states.values.last != expected, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(states.values.last, expected, "\(states.values)")
    }
}

/// Strings recorded from any queue, in order.
private final class ExitStates: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var values: [String] { lock.withLock { recorded } }

    func append(_ value: String) { lock.withLock { recorded.append(value) } }
}
