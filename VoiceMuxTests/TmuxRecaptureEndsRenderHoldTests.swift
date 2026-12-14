import Foundation
import XCTest

@testable import VoiceMux

/// tmux drops a paused pane's output until the client continues it, so a synchronized update (DEC mode 2026) open at
/// the pause loses its end. The recapture that comes with the continue ends it: GhosttyKit resizes the pane to the
/// state tmux reports, and a resize turns synchronized output off. Nothing in the app ends it, so this pins the kit's
/// part: without it the pane would stay frozen until the render hold's timeout.
@MainActor
final class TmuxRecaptureEndsRenderHoldTests: TmuxControllerTestCase {
    func testARecaptureEndsAnUpdateThePauseCutShort() async throws {
        let recorder = RecaptureHoldRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: .init(
                onPaneRenderHoldTimedOut: { paneID, _, _ in recorder.append("timedOut \(paneID)") },
                onPaneRenderHoldEnded: { paneID, _ in recorder.append("ended \(paneID)") }
            ),
            renderHoldTimeout: .milliseconds(400)
        )
        var number = harness.nextCommandNumber
        harness.controller.pump(Data((#"%output %0 \033[?2026hhalf a frame"# + "\n").utf8))
        await drain(harness.controller)
        harness.controller.pump(Data("%pause %0\n".utf8))
        await drain(harness.controller)
        let recapture = harness.recorder.takeStrings().joined().split(separator: "\n")
            .flatMap { $0.components(separatedBy: " ; ") }
        XCTAssertTrue(recapture.first?.hasPrefix("refresh-client -A '%0:continue'") == true, "\(recapture)")
        XCTAssertTrue(recapture.dropFirst().first?.hasPrefix("display-message -p -t %0") == true, "\(recapture)")

        var replies = responseBlocks(count: 1, commandNumber: &number)
        replies += responseBlock(commandNumber: &number, body: Self.paneState)
        replies += responseBlocks(count: max(recapture.count - 2, 0), commandNumber: &number)
        harness.controller.pump(Data(("%continue %0\n" + replies).utf8))
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(700))
        await drain(harness.controller)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        XCTAssertEqual(recorder.events, ["ended 0"], "the update outlived the recapture")
    }

    /// The pane-state line tmux answers the recapture's display-message with: a 44-row pane at the prompt.
    private static let paneState =
        "%0;83;44;0;0;1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;0;0;43;8,16;zsh;/tmp\n"
}

private final class RecaptureHoldRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    func append(_ event: String) { lock.withLock { recorded.append(event) } }
    var events: [String] { lock.withLock { recorded } }
}
