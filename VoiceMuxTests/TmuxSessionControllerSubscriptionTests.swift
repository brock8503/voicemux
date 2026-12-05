import XCTest

@testable import VoiceMux

/// tmux's `%subscription-changed` reaches the controller's callback with the subscription's name and value.
@MainActor
final class TmuxSessionControllerSubscriptionTests: TmuxControllerTestCase {
    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []

        func append(_ name: String, _ value: String) { lock.withLock { values.append("\(name)=\(value)") } }
        var all: [String] { lock.withLock { values } }
    }

    func testSubscriptionChangeReachesTheCallback() async throws {
        let received = Received()
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onSubscriptionChanged = { received.append($0, $1) }
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: callbacks
        )

        harness.controller.pump(Data("%subscription-changed voicemux-rev $1 - - - : x : y\n".utf8))
        await drain(harness.controller)

        try await waitUntil("the subscription change never reached the callback") { received.all == ["voicemux-rev=x : y"] }
        await shutDown(harness.controller)
    }

    /// Input with Enter tells the session which pane it went to, so that pane's shell history is read again;
    /// input without it doesn't.
    func testEnterSentToAPaneIsReported() async throws {
        let received = Received()
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onEnterSent = { received.append("enter", "\($0.rawValue)") }
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: callbacks
        )

        XCTAssertTrue(harness.controller.sendInput(paneID: 1, Data("ls".utf8)))
        XCTAssertTrue(harness.controller.sendInput(paneID: 2, Data("make test\r".utf8)))
        await drain(harness.controller)

        try await waitUntil("Enter was never reported") { received.all == ["enter=2"] }
        await shutDown(harness.controller)
    }
}
