import Foundation
import XCTest

@testable import VoiceMux

/// What tmux's answer to a command the controller sent does: a tracked input's completion, and the failure main
/// hears of for an action tmux refused. Pins them ahead of breaking up `handleCommandCompletion`.
@MainActor
final class TmuxSessionControllerCompletionTests: TmuxControllerTestCase {
    func testARefusedTrackedInputCompletesFalseAndIsReported() async throws {
        let failures = FailedRequests()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: failures.callbacks
        )
        let completed = expectation(description: "tracked input completed")
        let results = Results()
        XCTAssertTrue(harness.controller.sendTrackedInput(paneID: 0, Data("x".utf8), completion: { result in
            results.append(result)
            completed.fulfill()
        }))
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()
        var commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data(errorBlock(commandNumber: &commandNumber, body: "refused").utf8))
        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(results.values, [false])
        await settle { failures.requests == [.sendInput] }
        XCTAssertEqual(failures.requests, [.sendInput], "the refused input was not reported")
    }

    /// An action tmux refuses is reported once; one it runs isn't.
    func testARefusedActionIsReportedAndARunOneIsNot() async throws {
        let failures = FailedRequests()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: failures.callbacks
        )
        var commandNumber = harness.nextCommandNumber
        XCTAssertTrue(harness.controller.requestRenameWindow(windowID: 0, name: "ran"))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["rename-window -t @0 -- 'ran'\n"])
        harness.controller.pump(Data(responseBlock(commandNumber: &commandNumber).utf8))
        await drain(harness.controller)

        XCTAssertTrue(harness.controller.requestRenameWindow(windowID: 0, name: "refused"))
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()
        harness.controller.pump(Data(errorBlock(commandNumber: &commandNumber, body: "no").utf8))
        await drain(harness.controller)
        await settle { failures.requests == [.renameWindow] }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(failures.requests, [.renameWindow], "the refused rename alone is reported")
    }

    /// A completion for no command the controller sent changes nothing.
    func testAReplyToNoCommandIsIgnored() async throws {
        let failures = FailedRequests()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: failures.callbacks
        )
        var commandNumber = harness.nextCommandNumber + 40
        harness.controller.pump(Data(errorBlock(commandNumber: &commandNumber, body: "stray").utf8))
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(failures.requests, [])
        XCTAssertEqual(harness.recorder.takeStrings(), [])
    }

    /// Lets main run until `condition` holds, for a second at most.
    private func settle(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(1)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Tracked inputs' results, in order.
private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []

    var values: [Bool] { lock.withLock { recorded } }

    func append(_ value: Bool) { lock.withLock { recorded.append(value) } }
}

/// The requests main heard had failed, in order.
private final class FailedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var failed: [TmuxSessionController.Request] = []

    var requests: [TmuxSessionController.Request] { lock.withLock { failed } }

    var callbacks: TmuxSessionController.Callbacks {
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onRequestFailed = { request in self.lock.withLock { self.failed.append(request) } }
        return callbacks
    }
}
