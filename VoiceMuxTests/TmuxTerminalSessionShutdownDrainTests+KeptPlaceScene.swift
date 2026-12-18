import UIKit
import XCTest
@testable import VoiceMux

/// A pane of 200 numbered lines in its scroll container, with the terminal's side of the kept place
/// (`GhosttyKeptPlace`, the fork's `remux/keep_place.zig`) played over the pinned kit, which has none of it: the
/// test moves the real viewport where the terminal would put it back and says so through the surface's stub.
@MainActor
struct KeptPlaceScene {
    let fixture: TmuxTerminalSessionShutdownDrainTests.NativeFixture
    let managed: GhosttyManagedSurface
    let container: GhosttyPaneScrollContainerView
    let scrollView: UIScrollView
    let cell: CGFloat

    var controller: TmuxSessionController { fixture.session.controller }

    /// The scroll state of the real terminal, whatever the stub tells the surface.
    var engineState: GhosttySurfaceScrollState { managed.controlSurface.interactionState().scrollState }

    /// A program's repaint as tmux sends it, in one chunk: a synchronized update that homes, erases the screen and
    /// the history, and prints `early` rows and then the numbered `lines` again.
    static func repaint(early: Int = 0, lines: ClosedRange<Int>) -> Data {
        var text = #"\033[?2026h\033[H\033[2J\033[3J"#
        text += (0..<early).map { "early \($0)\\015\\012" }.joined()
        text += lines.map { "line \($0)\\015\\012" }.joined()
        text += #"\033[?2026l"#
        return Data("%output %0 \(text)\n".utf8)
    }

    /// Feeds `chunk` and waits for the terminal to have it, without a turn of main: nothing on main has heard of
    /// it yet.
    func feed(_ chunk: Data) {
        controller.pump(chunk)
        controller.queue.sync {}
    }

    /// The terminal keeps the place across the erase to come: until its rows are back it tells `state`, the one
    /// from before the erase.
    func enginePends(at state: GhosttySurfaceScrollState) {
        let restores = managed.keptPlaceTracker.stub?.place.restores ?? 0
        managed.keptPlaceTracker.stub = GhosttyKeptPlaceStub(
            place: GhosttyKeptPlace(pending: true, restores: restores), pendingState: state
        )
    }

    /// The row the terminal is asked for while the place is pending, in the numbers from before the erase.
    var pendingRow: UInt64? { managed.keptPlaceTracker.stub?.pendingState?.offset }

    /// The terminal puts the place back at `row` of the history printed again, under its lock, and counts it.
    func engineRestores(row: UInt64, cellOffset: Double) {
        _ = managed.controlSurface.scrollToPosition(row: row, cellOffset: cellOffset)
        let restores = managed.keptPlaceTracker.stub?.place.restores ?? 0
        managed.keptPlaceTracker.stub = GhosttyKeptPlaceStub(
            place: GhosttyKeptPlace(pending: false, restores: restores &+ 1), pendingState: nil
        )
    }

    /// The terminal gives the place up, its rows never printed again: pending ends with nothing put back, and the
    /// viewport stays where the erase left it, at the bottom.
    func engineDrops() {
        let restores = managed.keptPlaceTracker.stub?.place.restores ?? 0
        managed.keptPlaceTracker.stub = GhosttyKeptPlaceStub(
            place: GhosttyKeptPlace(pending: false, restores: restores), pendingState: nil
        )
    }

    func beginDrag() {
        container.scrollViewWillBeginDragging(scrollView)
    }

    /// The finger, or the coast after it, takes the content down by `rows`: earlier rows come into view.
    func scroll(upRows rows: CGFloat) {
        scrollView.contentOffset.y -= rows * cell
    }

    /// The renderer's next frame is on screen: drawn at the real terminal's viewport, as the renderer draws it.
    func showFrame() {
        managed.rendererShowedFrame(scroll: engineState)
        container.pinSurfaceToVisibleBounds()
    }

    /// What is drawn at the top edge of the pane's window: the number of the line there, and how far down that
    /// line the edge is, read from the frame on screen's rows and where the pane's view sits under the window.
    /// Throws when no frame's rows can be read: nothing drawn is a failure, not a pass.
    func drawnTop(file: StaticString = #filePath, line: UInt = #line) throws -> Double {
        let frame = try XCTUnwrap(
            managed.shownFrameScrollState, "no frame's scroll state: nothing drawn to check", file: file, line: line
        )
        let rows = try XCTUnwrap(managed.readScreenRowsForTesting(drawnAt: frame), file: file, line: line)
        let down = Double((scrollView.contentOffset.y - managed.view.frame.minY) / cell) + frame.cellOffset + 0.000_1
        let index = Int(down.rounded(.down))
        let row = rows.indices.contains(index) ? rows[index] : "no row \(index) of \(rows.count)"
        let number = try XCTUnwrap(
            GhosttyPaneScrollContainerView.lineNumber(in: row), "no numbered line at the window's top",
            file: file, line: line
        )
        return Double(number) + down - Double(index)
    }

    /// Lets what the controller and the terminal sent reach main, the clear's note and the terminal's changes.
    func settle(_ test: TmuxTerminalSessionShutdownDrainTests) async {
        for _ in 0..<3 {
            await test.drain(controller)
            managed.terminalDidChange()
        }
    }

    func waitForNoHeldFrame() async throws {
        for _ in 0..<150 where managed.isHoldingRedraw {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(managed.isHoldingRedraw, "the held frame never went")
    }
}

extension TmuxTerminalSessionShutdownDrainTests {
    /// The pane of `scrolledUpFixture`, at rest 60 rows above its bottom, in a scroll container in the window. With
    /// `tallWindow`, the screen ends that many points down the pane (the tall screen), and the pane follows its
    /// bottom with its grid travelling up the rows past that edge.
    func keptPlaceScene(tallWindow: CGFloat? = nil) async throws -> KeptPlaceScene {
        let (fixture, managed, _) = try await scrolledUpFixture()
        if let tallWindow {
            let screenBottom = TerminalTopOverscan.screenBottom
            TerminalTopOverscan.screenBottom = tallWindow
            addTeardownBlock { @MainActor in TerminalTopOverscan.screenBottom = screenBottom }
            managed.scrollToPosition(row: managed.scrollState.maxRow, cellOffset: 0)
        }
        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: managed, displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil, submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView)
        let cell = container.cellHeight(for: managed)
        XCTAssertGreaterThan(cell, 0)
        if let tallWindow {
            let travel = UInt64(((container.bounds.height - tallWindow) / cell).rounded(.down))
            managed.updateGridScroll { $0.take(targetRows: travel) }
            container.setNeedsLayout()
            container.layoutIfNeeded()
        }
        return KeptPlaceScene(
            fixture: fixture, managed: managed, container: container, scrollView: scrollView, cell: cell
        )
    }
}
