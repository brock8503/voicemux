import UIKit
import XCTest

@testable import VoiceMux

/// A program that draws every frame in its own synchronized update (Claude Code streaming) can end one and begin
/// the next in the same chunk of output. The pane is laid out by none of an open update, so the end has to reach
/// main as an end even when another update has already begun: otherwise the pane keeps the layout from before the
/// first update until the open one runs past its limit, seconds later.
extension TmuxTerminalSessionShutdownDrainTests {
    func testTheEndOfASynchronizedUpdateLaysThePaneOutWhenTheNextBeginsInTheSameChunk() async throws {
        let (fixture, surface) = try await makeGridFixture()
        let scene = try PinReturnScene(fixture: fixture, surface: surface, tallRows: 15, coverRows: 0)
        defer { scene.restore() }
        scene.layout()
        let controller = try XCTUnwrap(fixture.session.controller)
        func pump(_ text: String) async {
            controller.pump(Data("%output %0 \(text)\n".utf8))
            for _ in 0..<3 { await drain(controller) }
            surface.terminalDidChange()
            scene.layout()
        }
        let totalBefore = surface.scrollState.total
        let rows = (1...80).map { "stream line \($0)" }

        await pump(#"\033[?2026h"# + rows[..<20].joined(separator: #"\015\012"#))
        XCTAssertEqual(surface.scrollState.total, totalBefore, "the pane was laid out inside the open update")
        // The rest of the first update, its end, and the next update's start in one chunk.
        await pump(#"\015\012"# + rows[20...].joined(separator: #"\015\012"#) + #"\033[?2026l\033[?2026hnext"#)

        XCTAssertGreaterThanOrEqual(
            surface.scrollState.total, totalBefore + 70,
            "the first update's end didn't lay the pane out: \(totalBefore) rows, then \(surface.scrollState.total)"
        )
        await fixture.session.shutdown()
    }
}
