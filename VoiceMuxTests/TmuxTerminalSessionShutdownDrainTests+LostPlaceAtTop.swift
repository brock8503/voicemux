import UIKit
import XCTest

@testable import VoiceMux

/// A clear while the pane is scrolled up further than the repaint's history reaches (80 rows up, 30 after the
/// clear, on the phone's pipeline pane): the place isn't found, and it stands at the top of the history, the nearest
/// place there is, never at the bottom. A reconnect's replay still puts a place deeper than the history at the
/// bottom, which follows the replay until the place fits (`GhosttyPaneGridScroll.place`).
extension TmuxTerminalSessionShutdownDrainTests {
    func testAClearedPlaceDeeperThanTheRepaintsHistoryStandsAtItsTop() async throws {
        let (fixture, surface) = try await makeGridFixture()
        let scene = try PinReturnScene(fixture: fixture, surface: surface, tallRows: 15, coverRows: 0)
        defer { scene.restore() }
        surface.scrollToPosition(row: surface.scrollState.maxRow - 150, cellOffset: 0)
        surface.noteScrollRested()
        scene.layout()
        let controller = try XCTUnwrap(fixture.session.controller)
        XCTAssertEqual(Int(surface.scrollState.maxRow) - Int(surface.scrollState.offset), 150)

        let rows = (1...60).map { "repaint line \($0)" }.joined(separator: #"\015\012"#)
        let update = #"\033[?2026h\033[H\033[2J\033[3J"# + rows + #"\033[?2026l"#
        controller.pump(Data(("%output %0 " + update + "\n").utf8))
        for _ in 0..<3 { await drain(controller) }
        surface.terminalDidChange()
        for _ in 0..<500 where surface.isHoldingRedraw { try await Task.sleep(for: .milliseconds(20)) }
        scene.layout()

        let state = surface.scrollState
        XCTAssertFalse(surface.isHoldingRedraw, "the place was still being looked for")
        XCTAssertGreaterThan(state.maxRow, 0, "the repaint left no history to stand in")
        XCTAssertEqual(state.offset, 0, "the lost place isn't at the top: offset \(state.offset) of \(state.maxRow)")
        await fixture.session.shutdown()
    }
}
