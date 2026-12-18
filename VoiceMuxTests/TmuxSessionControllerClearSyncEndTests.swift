import XCTest
@testable import VoiceMux

/// The clear's hold ends the update it opened. Main hears of an end of the program's update only when the program
/// ended one under the hold: a resize's hold that waits for the reprint ends at that word (`synced`), so an update
/// only the controller opened, around a reprint with no update of its own, ended a rotation's hold before its output
/// went quiet.
@MainActor
final class TmuxSessionControllerClearSyncEndTests: TmuxControllerTestCase {
    /// A stand-in surface, never called: only a pane with a surface begins a hold, so it is there for `holdWakes` and
    /// gone before the clear's chunk is fed, which drops the pane's follow limit, and before the hold's end redraws.
    private static let fakeSurface = TmuxSessionController.TerminalSurfaceHandle(
        value: OpaquePointer(bitPattern: 0x10)!
    )

    private final class EndCount: @unchecked Sendable {
        var value = 0
    }

    func testAClearWithNoUpdateOfItsProgramsTellsMainOfNoEnd() async throws {
        let ends = try await endsHeard(after: #"%output %1 \033[2J\033[3J\033[Hreprint\015\012"# + "\n")
        XCTAssertEqual(ends, 0, "main heard of an end of an update the program never began")
    }

    func testAClearWhoseProgramEndsItsUpdateUnderTheHoldTellsMainOfTheEnd() async throws {
        let ends = try await endsHeard(
            after: #"%output %1 \033[?2026h\033[2J\033[3J\033[Hreprint\015\012\033[?2026l"# + "\n"
        )
        XCTAssertEqual(ends, 1, "the program's end of its update, fed as a start, never reached main")
    }

    /// Holds pane 1's wakes as the writer does for the clear in `line`, feeds it, and ends the hold as main hearing of
    /// the clear does: the ends of the program's updates main heard of.
    private func endsHeard(after line: String) async throws -> Int {
        let count = EndCount()
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onPaneRenderHoldEnded = { paneID, _ in
            if paneID == 1 { count.value += 1 }
        }
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3, callbacks: callbacks
        )
        let controller = harness.controller
        controller.queue.sync {
            controller.surfacesByPaneID[1] = Self.fakeSurface
            controller.holdWakes(afterClearing: [1])
            controller.surfacesByPaneID.removeValue(forKey: 1)
        }
        controller.pump(Data(line.utf8))
        let held = controller.queue.sync { controller.clearSyncHold.heldPanes }
        XCTAssertEqual(held, [1], "the clear's chunk ended the hold")
        controller.clearHeard(1)
        await drain(controller)
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        await shutDown(controller)
        return count.value
    }
}
