import Foundation
import XCTest

@testable import VoiceMux

/// A chunk that clears a pane empties its history as the controller feeds it, off main; main hears of the clear and
/// of the update that redraws the pane only after their hops. A pane's clear is unheard from before its chunk is fed
/// until main has run what the feed sent, so main ends nothing on the pane's state in between.
@MainActor
final class TmuxSessionControllerUnheardClearTests: TmuxControllerTestCase {
    func testAClearedPaneIsUnheardFromItsNoticeUntilMainHasRunWhatItsFeedSent() async throws {
        let seen = UnheardClearLog()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: .init(
                onPaneCleared: { paneID, _ in seen.note("cleared", paneID) },
                onPaneClearFed: { paneID in seen.note("fed", paneID) }
            )
        )
        seen.controller = harness.controller
        XCTAssertFalse(harness.controller.isClearUnheard(1))

        harness.controller.pump(Data((#"%output %1 \033[2J\033[3J\033[Hrepainted"# + "\n").utf8))
        await drain(harness.controller)
        await mainTurn()
        await mainTurn()

        XCTAssertEqual(seen.lines, ["cleared 1 unheard=true other=false", "fed 1 unheard=false other=false"])
        XCTAssertFalse(harness.controller.isClearUnheard(1))
    }

    private func mainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

private final class UnheardClearLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var controller: TmuxSessionController?

    func note(_ what: String, _ paneID: TmuxPaneID) {
        let unheard = controller?.isClearUnheard(paneID) ?? false
        let other = controller?.isClearUnheard(TmuxPaneID(0)) ?? false
        lock.withLock { recorded.append("\(what) \(paneID.rawValue) unheard=\(unheard) other=\(other)") }
    }

    var lines: [String] { lock.withLock { recorded } }
}
