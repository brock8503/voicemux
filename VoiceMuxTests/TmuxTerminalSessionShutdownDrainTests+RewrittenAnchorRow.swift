import XCTest

@testable import VoiceMux

/// Claude Code repaints its whole screen, and its status line and spinner change each time; the swipe probe's
/// pipeline ticks one row in three. A scrolled place whose top rows include such a row was never found by its rows
/// (`redraw.place found=false` at every repaint), so it rode its count of rows above the bottom, which a reprint
/// longer or shorter than the last moves. Most of its rows, unchanged and in order, find it.
extension TmuxTerminalSessionShutdownDrainTests {
    func testAReprintThatRewroteThePlacesTopRowStillFindsThePlace() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let top = try XCTUnwrap(before.first)

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        // The same body five rows longer below the place, with the place's top row rewritten.
        let reprint = (1...205).map { number -> String in
            let row = "line \(number)" == top ? "\(top) tick 2" : "line \(number)"
            return "%output %0 \(row)\\015\\012\n"
        }.joined()
        controller.pump(Data(reprint.utf8))
        for _ in 0..<3 { await drain(controller) }
        for _ in 0..<300 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(managed.isHoldingRedraw, "the frame stayed")

        let after = try XCTUnwrap(managed.readViewportRowsForTesting())
        XCTAssertEqual(after.first, "\(top) tick 2", "not at the place's rows: \(after.prefix(3))")
        XCTAssertEqual(Array(after.dropFirst().prefix(2)), Array(before.dropFirst().prefix(2)))
        XCTAssertEqual(managed.scrollState.rowsAboveBottom, 65)
        let place = logLines(store).first { $0.contains(" redraw.place ") } ?? "no redraw.place"
        XCTAssertTrue(place.contains(" found=true"), place)

        await fixture.session.shutdown()
    }

    /// The tolerance stops at most of the rows: a place with only one of its rows left is not found by it, and keeps
    /// its rows above the bottom.
    func testAReprintKeepingOnlyOneOfThePlacesRowsKeepsItsRowsAboveTheBottom() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let rewritten = Set(before.prefix(2))

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        let reprint = (1...205).map { number -> String in
            let row = "line \(number)"
            return "%output %0 \(rewritten.contains(row) ? "\(row) tick 2" : row)\\015\\012\n"
        }.joined()
        controller.pump(Data(reprint.utf8))
        for _ in 0..<3 { await drain(controller) }
        for _ in 0..<300 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(10)) }

        let place = logLines(store).first { $0.contains(" redraw.place ") } ?? "no redraw.place"
        XCTAssertTrue(place.contains(" found=false"), place)
        XCTAssertEqual(managed.scrollState.rowsAboveBottom, 60, place)

        await fixture.session.shutdown()
    }

    /// Repeated output can hold the place's rows twice. Of two copies with most of its rows, the one nearest where
    /// the place was is taken: the other is a jump.
    func testAPlaceWhoseRowsArePrintedTwiceTakesTheCopyNearestItsPlace() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let top = try XCTUnwrap(before.first)
        let first = try XCTUnwrap(Int(top.dropFirst("line ".count)))
        // The place's three rows again twenty rows below it, each copy with its top row rewritten.
        let copy = [first + 20: "\(top) tick 3", first + 21: before[1], first + 22: before[2]]

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        let reprint = (1...205).map { number -> String in
            let row = number == first ? "\(top) tick 2" : copy[number] ?? "line \(number)"
            return "%output %0 \(row)\\015\\012\n"
        }.joined()
        controller.pump(Data(reprint.utf8))
        for _ in 0..<3 { await drain(controller) }
        for _ in 0..<300 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(10)) }

        let after = try XCTUnwrap(managed.readViewportRowsForTesting())
        XCTAssertEqual(after.first, "\(top) tick 2", "not at the copy nearest the place: \(after.prefix(3))")
        XCTAssertEqual(managed.scrollState.rowsAboveBottom, 65)

        await fixture.session.shutdown()
    }
}
