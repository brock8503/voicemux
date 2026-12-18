import Foundation
import XCTest

@testable import VoiceMux

/// A capture of a pane that shows tmux's own protocol (`tmux -C` run in it) comes back with lines shaped like
/// notifications, inside the command's reply. They are the pane's text: the session isn't renamed by them.
final class TmuxSessionControllerReplyBodyTests: TmuxControllerTestCase {
    private static let oneWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", name: "shell"
    )

    func testARenameInsideAReplyIsNotFollowed() async throws {
        let renames = RenameRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.oneWindow, expectedPaneCount: 1,
            callbacks: .init(onSessionRenamed: { renames.renamed($0) })
        )

        harness.controller.pump(Data("%begin 90 90 1\n%session-renamed $42 bogus\n%end 90 90 1\n".utf8))
        harness.controller.pump(Data("%session-renamed $42 laptop work\n".utf8))
        await drain(harness.controller)
        for _ in 0..<200 where renames.names.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(renames.names, ["laptop work"])
    }
}

private final class RenameRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var renames: [String] = []

    func renamed(_ name: String) { lock.withLock { renames.append(name) } }
    var names: [String] { lock.withLock { renames } }
}
