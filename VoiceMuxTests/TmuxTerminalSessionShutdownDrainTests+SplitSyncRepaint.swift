import UIKit
import XCTest

@testable import VoiceMux

/// The pipeline dashboard (swarm/pipeline/pipeline-tui.py) repaints in one synchronized update: the cursor home, the
/// screen and its history cleared, then more rows than the screen holds. A phone gets that update in parts, and main
/// lays the pane out between them, with the history the clear emptied not yet filled again. The scroll content
/// shrinks by the history under the offset, so the live surface, and a held frame placed where it sits, show the
/// pane's rows shifted by the history's length until the next part (`redraw.heldMoved` dy=-982.7 then +982.7, the
/// phone's pipeline pane, 2026-12-19; probe.pin in the split-repaint UI test: content 130 to 100 rows, the surface 50
/// rows off for 50 to 90 ms each repaint). A hold that ends in that gap shows the live surface there, about 49 rows
/// off, then at the bottom (M4 run 20261219-170147-tmux-pj2-pin4).
///
/// Nothing inside an open synchronized update is a picture the pane should show, so the pane's place, its rows above
/// the bottom, mustn't change inside it, nor be lost once the update has put back as many rows as it cleared.
extension TmuxTerminalSessionShutdownDrainTests {
    func testThePanesPlaceDoesNotMoveInsideASynchronizedRepaintSplitAcrossChunks() async throws {
        let (fixture, surface) = try await makeGridFixture()
        let scene = try PinReturnScene(fixture: fixture, surface: surface, tallRows: 15, coverRows: 0)
        defer { scene.restore() }
        surface.scrollToPosition(row: surface.scrollState.maxRow - 30, cellOffset: 0)
        surface.noteScrollRested()
        scene.layout()
        let controller = try XCTUnwrap(fixture.session.controller)
        let cell = scene.cellHeight

        func place() -> String {
            String(
                format: "rise %.1f rows, offset %.1f of %.1f rows, ghostty %llu of %llu",
                Double(scene.container.surfaceRise / cell), Double(scene.scrollView.contentOffset.y / cell),
                Double(scene.scrollView.contentSize.height / cell),
                surface.scrollState.offset, surface.scrollState.total
            )
        }
        let before = place()
        func rowsAboveBottom() -> Int { Int(surface.scrollState.maxRow) - Int(surface.scrollState.offset) }
        XCTAssertEqual(rowsAboveBottom(), 30, "the pane isn't scrolled up 30 rows: \(before)")
        var places = ["before: " + before]
        func step(_ label: String, _ text: String) async {
            controller.pump(Data("%output %0 \(text)\n".utf8))
            for _ in 0..<3 { await drain(controller) }
            surface.terminalDidChange()
            scene.layout()
            places.append(label + ": " + place())
        }

        let rows = (1...150).map { row in row % 3 == 0 ? "pipe line \(row) tick 1" : "pipe line \(row) steady" }
        // The first part: the update's start, the clear, and fewer rows than the screen holds.
        let start = #"\033[?2026h\033[H\033[2J\033[3J"#
        await step("cleared, first part", start + rows[..<20].joined(separator: #"\015\012"#))
        let inside = rowsAboveBottom()
        await step("second part", #"\015\012"# + rows[20...].joined(separator: #"\015\012"#))
        await step("update ended", #"\033[?2026l"#)

        // A clear's hold puts the place back as it lets go: wait for it.
        for _ in 0..<200 where surface.isHoldingRedraw { try await Task.sleep(for: .milliseconds(20)) }
        scene.layout()
        places.append("hold ended: " + place())
        let report = places.joined(separator: "\n")
        XCTAssertEqual(inside, 30, "the pane's place moved inside the open update:\n" + report)
        XCTAssertEqual(rowsAboveBottom(), 30, "the update lost the pane's place:\n" + report)
        await fixture.session.shutdown()
    }
}
