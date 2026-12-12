import XCTest

@testable import VoiceMux

/// Only tmux's active pane's changes reach main (`TmuxPaneChangeCoalescer`), and a redraw hold counts a pane's output
/// from them, so a hold over a split's other pane saw none of its reprint and ended `no_output` while the reprint
/// showed (L528's unzoom). While main says a pane holds a redraw, its changes reach main too; a pane that holds none
/// sends nothing new, however much it streams.
final class TmuxHeldPaneChangesTests: TmuxControllerTestCase {
    /// A split of panes 0 (active) and 1.
    static let splitWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]",
        name: "window-0"
    )

    func testAPaneThatIsntActiveReachesMainOnlyWhileItHoldsARedraw() async throws {
        let changes = PaneChangeRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.splitWindow, expectedPaneCount: 2, callbacks: changes.callbacks
        )
        let controller = harness.controller

        // Streaming in the pane that isn't active, with no hold over it, sends main nothing.
        for line in 0..<20 { controller.pump(Data("%output %1 line \(line)\\015\\012\n".utf8)) }
        controller.pump(Data("%output %0 marker\n".utf8))
        try await waitUntil("the active pane's change didn't reach main") { changes.panes.contains(0) }
        XCTAssertFalse(changes.panes.contains(1), "an unheld pane that isn't active sent main its changes")

        // While main holds a redraw over it, its reprint reaches main, so the hold counts it.
        controller.notePaneHoldsRedraw(1, true)
        controller.pump(Data("%output %1 \\033[2J\\033[Hreprint\n".utf8))
        try await waitUntil("a held pane's output didn't reach main") { changes.panes.contains(1) }

        // Once the hold ends it streams to main no more.
        controller.notePaneHoldsRedraw(1, false)
        changes.reset()
        for line in 0..<20 { controller.pump(Data("%output %1 after \(line)\\015\\012\n".utf8)) }
        controller.pump(Data("%output %0 marker\n".utf8))
        try await waitUntil("the active pane's change didn't reach main") { changes.panes.contains(0) }
        XCTAssertFalse(changes.panes.contains(1), "a pane whose hold ended still sent main its changes")

        await shutDown(controller)
    }

    /// tmux sends a pane's reprint right behind the layout change or the clear that starts its hold, often in the same
    /// read, and the writer queue takes it before main's word that the pane holds arrives. A change the queue dropped
    /// for that pane within `heldCatchUp` reaches main as soon as the hold's word does, so the hold counts the reprint;
    /// an older one doesn't.
    func testAReprintTheQueueTookBeforeTheHoldsWordStillReachesMain() async throws {
        let changes = PaneChangeRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.splitWindow, expectedPaneCount: 2, callbacks: changes.callbacks
        )
        let controller = harness.controller

        controller.pump(Data("%output %1 \\033[2J\\033[Hreprint\n".utf8))
        await drain(controller)
        XCTAssertFalse(changes.panes.contains(1), "an unheld pane that isn't active sent main its changes")
        controller.notePaneHoldsRedraw(1, true)
        try await waitUntil("a reprint taken just before the hold's word didn't reach main") {
            changes.panes.contains(1)
        }

        controller.notePaneHoldsRedraw(1, false)
        controller.pump(Data("%output %1 old\n".utf8))
        await drain(controller)
        try await Task.sleep(for: TmuxPaneChangeCoalescer.heldCatchUp + .milliseconds(100))
        changes.reset()
        controller.notePaneHoldsRedraw(1, true)
        controller.pump(Data("%output %0 marker\n".utf8))
        try await waitUntil("the active pane's change didn't reach main") { changes.panes.contains(0) }
        XCTAssertFalse(changes.panes.contains(1), "a change older than the catch-up reached main with the hold's word")

        await shutDown(controller)
    }
}

extension TmuxHeldPaneChangesTests {
    /// A tmux-size hold takes its first change as the pane taking the size (the recapture after the layout change,
    /// `awaitsResizeChange`), and only the next as output. When the recapture and the whole reprint were taken before
    /// the hold's word, one change would fill that slot and the hold would end `no_output`; two reach main, so the
    /// second counts as the reprint (the surface's side: `testAClientSizeSentHoldsTheFocusedPaneFromTheSend`). A single
    /// dropped change, the recapture alone, reaches main once, so the reprint still to come counts.
    func testAHoldsWordReplaysTheResizeSlotAndTheReprintTakenBeforeIt() async throws {
        let changes = PaneChangeRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.splitWindow, expectedPaneCount: 2, callbacks: changes.callbacks
        )
        let controller = harness.controller

        controller.pump(Data("%output %1 recaptured\n".utf8))
        await drain(controller)
        controller.pump(Data("%output %1 \\033[2J\\033[Hreprint\n".utf8))
        await drain(controller)
        controller.notePaneHoldsRedraw(1, true)
        try await waitUntil("the resize's change and the reprint's didn't both reach main") {
            changes.panes.filter { $0 == 1 }.count == 2
        }

        controller.notePaneHoldsRedraw(1, false)
        try await Task.sleep(for: TmuxPaneChangeCoalescer.heldCatchUp + .milliseconds(100))
        changes.reset()
        controller.pump(Data("%output %1 recaptured again\n".utf8))
        await drain(controller)
        controller.notePaneHoldsRedraw(1, true)
        controller.pump(Data("%output %0 marker\n".utf8))
        try await waitUntil("the active pane's change didn't reach main") { changes.panes.contains(0) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(changes.panes.filter { $0 == 1 }.count, 1, "a single dropped change reached main more than once")

        await shutDown(controller)
    }
}

/// The panes whose changes reached main, in order.
@MainActor
private final class PaneChangeRecorder {
    private(set) var panes: [TmuxPaneID] = []

    func reset() { panes.removeAll() }

    var callbacks: TmuxSessionController.Callbacks {
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onActivePaneChanged = { [self] paneID in
            MainActor.assumeIsolated { panes.append(paneID) }
        }
        return callbacks
    }
}
