import Foundation
import XCTest

@testable import VoiceMux

/// Another tmux client renames the session this one is attached to. GhosttyKit's client never reports the new name, so
/// the controller reads tmux's `%session-renamed` itself: the topology comes out under the new name, and the session's
/// owner hears of it, so a reconnect reattaches by it.
final class TmuxSessionControllerOutsideRenameTests: TmuxControllerTestCase {
    private static let oneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", name: "shell"
    )

    func testAnOutsideRenameOfThisSessionIsFollowed() async throws {
        let recorder = OutsideRenameRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.oneWindow, expectedPaneCount: 1,
            callbacks: .init(onTopology: { recorder.topology($0) }, onSessionRenamed: { recorder.renamed($0) })
        )
        XCTAssertEqual(recorder.latest?.sessionName, "main")

        harness.controller.pump(Data("%session-renamed $42 laptop work\n".utf8))
        await drain(harness.controller)
        try await waitUntil { recorder.latest?.sessionName == "laptop work" && recorder.names == ["laptop work"] }
        XCTAssertEqual(recorder.latest?.windows.map(\.id), [TmuxWindowID(rawValue: 0)], "the windows are kept")
    }

    func testAnotherSessionsRenameChangesNothing() async throws {
        let recorder = OutsideRenameRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.oneWindow, expectedPaneCount: 1,
            callbacks: .init(onTopology: { recorder.topology($0) }, onSessionRenamed: { recorder.renamed($0) })
        )
        let topologies = recorder.count

        harness.controller.pump(Data("%session-renamed $7 other\n".utf8))
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(recorder.count, topologies)
        XCTAssertEqual(recorder.names, [])
        XCTAssertEqual(recorder.latest?.sessionName, "main")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }
}

private final class OutsideRenameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [TmuxSessionController.TopologySnapshot] = []
    private var renames: [String] = []

    func topology(_ snapshot: TmuxSessionController.TopologySnapshot) { lock.withLock { snapshots.append(snapshot) } }
    func renamed(_ name: String) { lock.withLock { renames.append(name) } }

    var latest: TmuxSessionController.TopologySnapshot? { lock.withLock { snapshots.last } }
    var count: Int { lock.withLock { snapshots.count } }
    var names: [String] { lock.withLock { renames } }
}
