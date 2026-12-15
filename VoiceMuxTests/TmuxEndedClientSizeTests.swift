import Foundation
import XCTest

@testable import VoiceMux

/// A Settings change sizes every open session, and one whose tmux client has ended, behind its card on another
/// server, can't take the size: it keeps it, sends nothing, and reports no failure, so no "Couldn't resize the
/// session" toast covers the screen in front.
@MainActor
final class TmuxEndedClientSizeTests: TmuxControllerTestCase {
    func testAClientTmuxEndedKeepsItsSizesWithoutAFailure() async throws {
        let failures = SizeFailures()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: failures.callbacks
        )
        harness.controller.pump(Data("%exit\n".utf8))
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()

        try await sendThreeSizes(to: harness.controller)

        XCTAssertEqual(failures.requests, [], "an ended client's sizes were reported as failures")
        XCTAssertEqual(harness.recorder.takeStrings(), [], "an ended client's sizes were written")
    }

    func testAClosedLinkTakesNoSizes() async throws {
        let failures = SizeFailures()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: failures.callbacks
        )
        harness.controller.transportClosed()
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()

        try await sendThreeSizes(to: harness.controller)

        XCTAssertEqual(failures.requests, [])
        XCTAssertEqual(harness.recorder.takeStrings(), [], "sizes were written to a closed link")
    }

    func testALiveClientStillSendsItsSize() async throws {
        let failures = SizeFailures()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: failures.callbacks
        )

        harness.controller.setClientSize(cols: 160, rows: 40)
        await drain(harness.controller)

        XCTAssertEqual(failures.requests, [])
        XCTAssertTrue(
            harness.recorder.takeStrings().joined().contains("refresh-client -C 160x40"),
            "a live client didn't send its new size"
        )
    }

    private func sendThreeSizes(to controller: TmuxSessionController) async throws {
        for cols: UInt32 in [160, 170, 180] {
            controller.setClientSize(cols: cols, rows: 40)
            await drain(controller)
        }
        // The failure callback goes through main.
        try await Task.sleep(for: .milliseconds(100))
    }
}

/// An ended session the Settings change reached comes back at the new settings when it reconnects.
@MainActor
final class EndedSessionReconnectSizeTests: XCTestCase {
    func testAnEndedSessionReconnectsAtTheWidthSetWhileItWasEnded() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let front = SavedWorkspace(serverID: server.id, sessionName: "front")
        let ended = SavedWorkspace(serverID: server.id, sessionName: "ended")
        let harness = makeRootModelHarness(
            servers: [server], workspaces: [front, ended], composer: GhosttyComposerModel()
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: ended.id)
        report(.connected, for: ended.id, in: harness)
        await harness.model.connect(to: front.id)
        report(.connected, for: front.id, in: harness)
        let gone = TerminalDisconnectReason(kind: .sessionEnded, message: "tmux has no session by this name")
        report(.disconnected(gone), for: ended.id, in: harness)

        await harness.model.updateTerminalSettings { $0.terminalWidthPercent = 200 }
        harness.model.reconnectActiveSession(ended.id, source: .manualButton)

        let session = try XCTUnwrap(harness.model.activeSessions.first { $0.id == ended.id })
        guard case .tmux(let model) = harness.model.terminalRuntime(for: session) else {
            return XCTFail("the reconnect has no tmux screen")
        }
        XCTAssertEqual(model.currentTerminalSettings.terminalWidthPercent, 200)
    }

    private func report(
        _ state: TerminalRuntimeState,
        for id: SavedWorkspace.ID,
        in harness: VoiceMuxRootModelHarness
    ) {
        guard let instanceID = harness.model.activeSessions.first(where: { $0.id == id })?.instanceID else {
            return XCTFail("no session")
        }
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: state, source: .readiness
        ))
    }
}

/// The requests main heard had failed, in order.
private final class SizeFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var failed: [TmuxSessionController.Request] = []

    var requests: [TmuxSessionController.Request] { lock.withLock { failed } }

    var callbacks: TmuxSessionController.Callbacks {
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onRequestFailed = { request in self.lock.withLock { self.failed.append(request) } }
        return callbacks
    }
}
