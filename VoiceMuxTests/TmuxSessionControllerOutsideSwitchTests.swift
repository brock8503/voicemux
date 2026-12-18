import Foundation
import XCTest

@testable import VoiceMux

/// tmux moves this client to another session. Under `detach-on-destroy off` it does that when another client kills the
/// session, and then says the server's sessions changed: the session the app has open is gone, so the controller ends
/// it there (`.sessionEnded`, the ended card) and feeds GhosttyKit nothing of the other session. A move with no
/// sessions change, a `switch-client` aimed at this client while its session lives, is followed as a rename.
final class TmuxSessionControllerOutsideSwitchTests: TmuxControllerTestCase {
    private static let oneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", name: "shell"
    )

    func testAMoveAfterAKillEndsTheSession() async throws {
        let (harness, recorder) = try await attached()

        harness.controller.pump(Data("%session-changed $7 other\n%sessions-changed\n%output %0 x\n".utf8))
        await drain(harness.controller)
        harness.controller.pump(Data("%output %0 y\n%window-add @9\n".utf8))
        await drain(harness.controller)
        try await waitUntil { recorder.states.last == .detached(.sessionEnded) }

        XCTAssertEqual(recorder.names, [], "the move was taken for a rename")
        XCTAssertEqual(harness.recorder.takeStrings(), [], "GhosttyKit was fed the other session")
    }

    func testTheKillsSessionsChangeMayComeInTheNextChunk() async throws {
        let (harness, recorder) = try await attached()

        harness.controller.pump(Data("%session-changed $7 other\n".utf8))
        await drain(harness.controller)
        harness.controller.pump(Data("%sessions-changed\n%unlinked-window-close @0\n".utf8))
        await drain(harness.controller)
        try await waitUntil { recorder.states.last == .detached(.sessionEnded) }

        XCTAssertEqual(recorder.names, [])
        XCTAssertEqual(harness.recorder.takeStrings(), [], "GhosttyKit was fed the other session")
    }

    func testAMoveWhileTheSessionLivesIsFollowed() async throws {
        let (harness, recorder) = try await attached()

        harness.controller.pump(Data("%session-changed $7 other\n".utf8))
        await drain(harness.controller)
        try await waitUntil { recorder.names == ["other"] }

        XCTAssertNotEqual(recorder.states.last, .detached(.sessionEnded))
    }

    func testASessionsChangeAloneEndsNothing() async throws {
        let (harness, recorder) = try await attached()

        harness.controller.pump(Data("%sessions-changed\n".utf8))
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(TmuxSessionController.outsideSwitchWaitMilliseconds + 200))

        XCTAssertEqual(recorder.names, [])
        XCTAssertNotEqual(recorder.states.last, .detached(.sessionEnded))
    }

    private func attached() async throws -> (ReadyControllerHarness, OutsideSwitchRecorder) {
        let recorder = OutsideSwitchRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.oneWindow, expectedPaneCount: 1,
            callbacks: .init(onState: { recorder.state($0) }, onSessionRenamed: { recorder.renamed($0) })
        )
        _ = harness.recorder.takeStrings()
        return (harness, recorder)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }
}

private final class OutsideSwitchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var renames: [String] = []
    private var seen: [TmuxSessionController.SessionState] = []

    func renamed(_ name: String) { lock.withLock { renames.append(name) } }
    func state(_ state: TmuxSessionController.SessionState) { lock.withLock { seen.append(state) } }
    var names: [String] { lock.withLock { renames } }
    var states: [TmuxSessionController.SessionState] { lock.withLock { seen } }
}
