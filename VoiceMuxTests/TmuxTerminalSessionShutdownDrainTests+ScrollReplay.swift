import XCTest

@testable import VoiceMux

/// The slow scroll jump (phone recording of 2026-12-17, build 504834): a pane whose program repaints about every
/// 1.4 s by clearing its screen, erasing its history and printing every row again, inside one synchronized update.
/// The erase takes Ghostty's viewport, the only record of the rows the user was reading, to the bottom. With the
/// pane at rest in its history the app put the place back unseen; with a finger on it the picture jumped: a frame
/// of the pane's bottom, or other rows a screen or more away, 9 times in 54 s.
///
/// These replay that over the real controller, surface and scroll container (`ScrollReplayHarness`) and judge only
/// what was DRAWN, frame by frame (`DrawnPlaceOracle`): they hold however the place is kept, in the fork or in the
/// app. The clear and the reprint arrive in one chunk and nothing is drained after it, so main hears of the clear
/// beside the feed, as on the phone.
extension TmuxTerminalSessionShutdownDrainTests {
    /// The finger drags slowly up the history (80 pt a second) while the pane repaints. The phone showed the
    /// pane's bottom for a frame, or landed on other rows. Every frame must show the rows the finger is on.
    func testASlowDragKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay()
        try await replay.rest(rowsAboveBottom: 60)
        replay.beginDrag()
        try await replay.drag(rows: 4)
        replay.feedClearAndReprint()
        try await replay.drag(rows: 4)
        replay.endDrag()
        try await replay.stay(seconds: 0.5)
        let oracle = await replay.finish()
        checkDrawnPlace(oracle, slackRows: 1, fingerMoves: true)
    }

    /// The control: the finger has lifted and the pane rests in its history while it repaints. The phone showed no
    /// change at all there (9 of 9 repaints at rest), so the picture must not move by a pixel.
    func testARestKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay()
        try await replay.rest(rowsAboveBottom: 60)
        try await replay.stay(seconds: 0.5)
        replay.feedClearAndReprint()
        try await replay.stay(seconds: 1.5)
        let oracle = await replay.finish()
        checkDrawnPlace(oracle, slackRows: 0, fingerMoves: false)
    }

    /// The finger is down and still for 2 s while the pane repaints (23.3 s in the recording: a frame of the pane's
    /// bottom, then the same rows again). A still finger moves nothing: the picture must not move at all.
    func testAStillFingerKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay()
        try await replay.rest(rowsAboveBottom: 60)
        replay.beginDrag()
        try await replay.stay(seconds: 1)
        replay.feedClearAndReprint()
        try await replay.stay(seconds: 1)
        replay.endDrag()
        try await replay.stay(seconds: 0.3)
        let oracle = await replay.finish()
        checkDrawnPlace(oracle, slackRows: 0, fingerMoves: false)
    }

    /// The finger comes down on a pane at rest in its history and holds still; 0.3 s later the pane repaints,
    /// while the renderer is still awake: it draws the erase's bottom before main puts the place back (a still
    /// finger 1 s on finds it idle, and a finger that has just moved rows has had its place set by the move).
    /// A held finger moves nothing: the picture must not move at all.
    func testAHeldFingerKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay()
        try await replay.rest(rowsAboveBottom: 60)
        replay.beginDrag()
        try await replay.stay(seconds: 0.3)
        replay.feedClearAndReprint()
        try await replay.stay(seconds: 1)
        replay.endDrag()
        try await replay.stay(seconds: 0.3)
        let oracle = await replay.finish()
        checkDrawnPlace(oracle, slackRows: 0, fingerMoves: false)
    }

    /// The finger has flicked and the scroll coasts while the pane repaints. The coast is played by the harness,
    /// not by UIKit (`ScrollReplayHarness.beginCoast` says what that leaves out): the picture must go on along the
    /// coast's path through the repaint, and still be moving after it.
    func testACoastKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay()
        try await replay.rest(rowsAboveBottom: 60)
        replay.beginDrag()
        try await replay.drag(rows: 2, pointsPerSecond: 300)
        replay.beginCoast(pointsPerSecond: 600)
        try await replay.coast(seconds: 0.4)
        replay.feedClearAndReprint()
        try await replay.coast(seconds: 1.2)
        replay.endCoast()
        try await replay.stay(seconds: 0.5)
        let oracle = await replay.finish()
        checkDrawnPlace(oracle, slackRows: 1, fingerMoves: true)
    }

    /// The tall screen: the pane runs 16 rows past the screen's bottom edge, and the finger drags slowly from 3
    /// rows above the followed bottom, inside the tall grid's travel, where Ghostty's viewport is still at its
    /// bottom and the surface moves instead (8.17 s and 9.41 s in the recording: the picture stepped 2 rows). A
    /// clear resets the grid's travel (`noteCleared`, `resetGridScroll`), which only this screen has.
    func testASlowDragFromThreeRowsUpOnTheTallScreenKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay(tallRows: 16)
        try await replay.wait(for: "a tall pane whose grid travels 10 rows or more") {
            replay.isTall && replay.gridTravelRows >= 10
        }
        try await slowDragFromThreeRowsUp(replay)
    }

    /// The tall screen's twin on the short screen: the same pane, finger, drag and clear, from 3 rows above the
    /// bottom. "16 rows past the edge" has no meaning here: the pane ends at the screen's edge and its grid travels
    /// nothing, so 3 rows up is 3 rows of the history, with Ghostty's viewport 3 rows above its bottom. The closest
    /// equivalent is the same distance from the bottom. A fault of the grid's travel fails the tall test alone;
    /// one that fails both is the clear's.
    func testASlowDragFromThreeRowsUpOnTheShortScreenKeepsItsDrawnPlaceThroughAClearAndReprint() async throws {
        let replay = try await makeScrollReplay()
        XCTAssertFalse(replay.isTall, "the short screen's pane runs past the screen's edge")
        XCTAssertEqual(replay.gridTravelRows, 0, "the short screen's grid travels")
        try await slowDragFromThreeRowsUp(replay)
    }

    // MARK: Helpers

    /// The grid fixture's pane (`line 1` to `line 200`, at its bottom) in a scroll container of its own, torn down
    /// with the test.
    private func makeScrollReplay(tallRows: Int? = nil) async throws -> ScrollReplayHarness {
        let (fixture, surface) = try await makeGridFixture()
        do {
            let replay = try ScrollReplayHarness(fixture: fixture, surface: surface, tallRows: tallRows)
            addTeardownBlock { @MainActor in await replay.tearDown() }
            return replay
        } catch {
            fixture.window.isHidden = true
            await fixture.session.shutdown()
            throw error
        }
    }

    /// The tall screen's scenario and its short twin's: from a rest 3 rows above the bottom, a slow drag of 3 rows,
    /// the repaint, and 3 rows more.
    private func slowDragFromThreeRowsUp(
        _ replay: ScrollReplayHarness, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await replay.rest(rowsAboveBottom: 3)
        replay.beginDrag()
        try await replay.drag(rows: 3)
        replay.feedClearAndReprint()
        try await replay.drag(rows: 3)
        replay.endDrag()
        try await replay.stay(seconds: 0.5)
        let oracle = await replay.finish()
        checkDrawnPlace(oracle, slackRows: 1, fingerMoves: true, file: file, line: line)
    }

    /// The checks every scenario shares, over the whole recording and over the half second after the clear:
    /// enough of it was read, no step the finger did not make, never the pane's bottom, the place the finger's
    /// travel predicts once the reprint is in, (`fingerMoves`) a picture the finger still moves after it, and
    /// text that agrees with the frames' row numbers wherever it could be read fresh.
    /// `slackRows` is 1 for a moving finger and 0 for one still or lifted.
    private func checkDrawnPlace(
        _ oracle: DrawnPlaceOracle, slackRows: Double, fingerMoves: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let afterClear = oracle.window(from: "clear")
        let unreadable = oracle.readabilityFailures(in: oracle.window(from: "clear", seconds: 0.5))
            + oracle.readabilityFailures(in: 0...(oracle.samples.last?.time ?? 0))
        let checks: [(String, [String])] = [
            ("samples that could not be read", unreadable),
            ("the picture moved more than the finger", oracle.continuityFailures(slackRows: slackRows)),
            ("the pane's bottom was drawn", oracle.bottomFailures(bottomLine: ScrollReplayHarness.lineCount)),
            ("the picture left the finger's place", oracle.placeFailures(slackRows: slackRows)),
            ("the finger stopped moving the picture", fingerMoves ? oracle.movementFailures(in: afterClear) : []),
            ("a frame's text was not its rows' lines", oracle.textFailures())
        ]
        for (what, failures) in checks where !failures.isEmpty {
            let shown = (oracle.notes + failures.prefix(6)).joined(separator: "\n")
            XCTFail("\(what), \(failures.count) time(s):\n\(shown)", file: file, line: line)
        }
        // Kept for a pass too: its notes say what a pass is not evidence of (a coast the harness played).
        let attachment = XCTAttachment(string: oracle.log)
        attachment.name = "drawn-place-samples"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
