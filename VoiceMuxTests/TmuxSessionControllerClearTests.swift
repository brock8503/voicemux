import Foundation
import XCTest

@testable import VoiceMux

/// A full clear in a pane's output reaches main as `onPaneCleared` for that pane, so the pane can hold its frame
/// before the cleared screen is drawn.
@MainActor
final class TmuxSessionControllerClearTests: TmuxControllerTestCase {
    func testAFullClearIsReportedOnceForItsPane() async throws {
        let recorder = ClearRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: .init(onPaneCleared: { paneID, _ in recorder.append(paneID) })
        )

        harness.controller.pump(Data((#"%output %0 hello\015\012"# + "\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.panes, [], "ordinary output is no clear")

        harness.controller.pump(Data((#"%output %1 \033[2J\033[3J\033[H"# + "\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.panes, [1])

        // The sequence split across two of the transport's chunks.
        harness.controller.pump(Data(#"%output %2 \03"#.utf8))
        harness.controller.pump(Data((#"3[3Jpane 2 line 1"# + "\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.panes, [1, 2])
    }

    /// vim's leave of its alternate screen lost to a pause leaves the pane following tmux's word, so a later full
    /// clear in it is reported.
    func testAPausedPanesClearsCountAgain() async throws {
        let recorder = ClearRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: .init(onPaneCleared: { paneID, _ in recorder.append(paneID) })
        )
        harness.controller.pump(Data((#"%output %1 \033[?1049h"# + "\n").utf8))
        harness.controller.pump(Data((#"%output %1 \033[3J"# + "\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.panes, [], "a clear on the alternate screen")

        harness.controller.pump(Data("%pause %1\n".utf8))
        harness.controller.pump(Data((#"%output %1 \033[3J"# + "\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        XCTAssertEqual(recorder.panes, [1])
    }

    private func mainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

private final class ClearRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TmuxPaneID] = []

    func append(_ paneID: TmuxPaneID) {
        lock.withLock { recorded.append(paneID) }
    }

    var panes: [TmuxPaneID] {
        lock.withLock { recorded }
    }
}
