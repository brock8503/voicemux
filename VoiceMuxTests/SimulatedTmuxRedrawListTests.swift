import XCTest
@testable import VoiceMux

/// What `SimulatedTmuxServer.Redraw(list:)` reads from each item of `VOICEMUX_UI_TEST_TMUX_REDRAW`: its value, the
/// values it turns away, and what a later item of the same name does to an earlier one.
final class SimulatedTmuxRedrawListTests: XCTestCase {
    typealias Redraw = SimulatedTmuxServer.Redraw

    /// The redraws with `change` made to them, as the list's items should leave them.
    private func expected(_ change: (inout Redraw) -> Void) -> Redraw {
        var redraw = Redraw()
        change(&redraw)
        return redraw
    }

    private func assertList(
        _ list: String, reads change: (inout Redraw) -> Void, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(Redraw(list: list), expected(change), "\(list)", file: file, line: line)
    }

    func testAnEmptyOrUnknownListIsTheDefaults() {
        assertList("", reads: { _ in })
        assertList(",,", reads: { _ in })
        assertList("bogus,bogus=3,SYNC,=5", reads: { _ in })
    }

    func testFlagsAreSetWithOrWithoutAValue() {
        assertList("reprint_on_resize", reads: { $0.reprintsOnResize = true })
        assertList("reprint_on_resize=0", reads: { $0.reprintsOnResize = true })
        assertList("spinner_sync", reads: { $0.spinnerSync = true })
        assertList("ink_hidden_cursor=x", reads: { $0.inkHidesCursor = true })
        assertList("sync", reads: { $0.syncFrames = true })
        assertList("client_pause", reads: { $0.clientPause = true })
        assertList(" sync , client_pause ", reads: { $0.syncFrames = true; $0.clientPause = true })
    }

    func testSecondsItemsReadAPositiveNumber() {
        assertList("clear_3j_after=2.5", reads: { $0.clearAfter = .seconds(2.5) })
        assertList("alternate_after=3", reads: { $0.alternateAfter = .seconds(3) })
        assertList("alternate_exit_after=4", reads: { $0.alternateExitAfter = .seconds(4) })
        assertList("wide_client_after=1", reads: { $0.wideClientAfter = .seconds(1) })
        assertList("region_clear=0.5", reads: { $0.regionClearEvery = .seconds(0.5) })
        assertList("pause_every=6", reads: { $0.pauseEvery = .seconds(6) })
        assertList("clear_3j_after = 2", reads: { $0.clearAfter = .seconds(2) })
    }

    func testMillisecondsItemsReadAPositiveNumber() {
        assertList("sync_block=3000", reads: { $0.syncBlock = .milliseconds(3000) })
        assertList("recapture_delay=250", reads: { $0.recaptureDelay = .milliseconds(250) })
        assertList("rulers=120", reads: { $0.rulerDelay = .milliseconds(120) })
        assertList("ink_box=80.5", reads: { $0.inkBoxDelay = .milliseconds(80.5) })
    }

    func testNumberItemsReadAPositiveNumber() {
        assertList("straddle_live=30", reads: { $0.straddleRows = 30 })
        assertList("straddle_live=0.5", reads: { $0.straddleRows = 0 })
        assertList("spinner_fps=12.9", reads: { $0.spinnerFPS = 12 })
        assertList("spinner_fps=0.5", reads: { _ in })
        assertList("ink_live=8", reads: { $0.inkRows = 8 })
        assertList("ink_live=2", reads: { $0.inkRows = 5 })
        assertList("ink_fps=30", reads: { $0.inkFPS = 30 })
        assertList("ink_stream=2.5", reads: { $0.inkStream = 2.5 })
        assertList("alt_fps=24", reads: { $0.altFPS = 24 })
        assertList("alt_toggle=1.5", reads: { $0.altToggle = 1.5 })
        assertList("appends=40", reads: { $0.appendRate = 40 })
        assertList("long_line=200", reads: { $0.longLineRate = 200 })
    }

    func testAMissingZeroNegativeOrWordValueIsNoValue() {
        for value in ["", "=", "=0", "=-3", "=x", "=3s"] {
            assertList("clear_3j_after\(value)", reads: { _ in })
            assertList("straddle_live\(value)", reads: { _ in })
            assertList("sync_block\(value)", reads: { _ in })
            assertList("ink_live\(value)", reads: { _ in })
            assertList("appends\(value)", reads: { _ in })
            assertList("rulers\(value)", reads: { _ in })
            assertList("ink_fps\(value)", reads: { _ in })
            assertList("ink_stream\(value)", reads: { _ in })
            assertList("alt_fps\(value)", reads: { _ in })
        }
    }

    func testALaterItemReplacesAnEarlierOneAndABadValueClearsIt() {
        assertList("appends=4,appends=9", reads: { $0.appendRate = 9 })
        assertList("clear_3j_after=2,clear_3j_after=0", reads: { _ in })
        assertList("rulers=100,rulers", reads: { _ in })
        assertList("alt=editor,alt=bogus", reads: { _ in })
        assertList("alt_chunks=3:20,alt_chunks=1:20", reads: { _ in })
    }

    func testABadRateKeepsTheOneBeforeIt() {
        assertList("ink_fps=20,ink_fps=0", reads: { $0.inkFPS = 20 })
        assertList("ink_stream=3,ink_stream=x", reads: { $0.inkStream = 3 })
        assertList("alt_fps=6,alt_fps=-1", reads: { $0.altFPS = 6 })
    }

    func testAltNamesTheProgram() {
        for program in SimulatedTmuxServer.AlternateProgram.allCases {
            assertList("alt=\(program.rawValue)", reads: { $0.altProgram = program })
        }
        assertList("alt = pager", reads: { $0.altProgram = .pager })
        assertList("alt", reads: { _ in })
        assertList("alt=Editor", reads: { _ in })
    }

    func testAltChunksReadACountOverOneAndAGap() {
        assertList("alt_chunks=3:40", reads: { $0.altChunks = .init(count: 3, gap: .milliseconds(40)) })
        assertList("alt_chunks=2:0", reads: { $0.altChunks = .init(count: 2, gap: .milliseconds(0)) })
        assertList("alt_chunks=4:10:footer", reads: {
            $0.altChunks = .init(count: 4, gap: .milliseconds(10), footerFirst: true)
        })
        assertList("alt_chunks=4:10:header", reads: { $0.altChunks = .init(count: 4, gap: .milliseconds(10)) })
        for bad in ["alt_chunks", "alt_chunks=3", "alt_chunks=1:40", "alt_chunks=3:-1", "alt_chunks=x:3:5"] {
            assertList(bad, reads: { _ in })
        }
    }

    func testReprintMillisecondsSetThePacingWhenPositive() {
        XCTAssertEqual(Redraw(list: "", reprintMilliseconds: 900), expected { $0.reprintPacing = .milliseconds(900) })
        XCTAssertEqual(Redraw(list: "sync", reprintMilliseconds: 0), expected { $0.syncFrames = true })
        XCTAssertEqual(Redraw(list: "", reprintMilliseconds: -5), Redraw())
        XCTAssertEqual(Redraw(list: "", reprintMilliseconds: nil), Redraw())
    }

    func testAFullListReadsEveryItem() {
        let list = "reprint_on_resize,sync_block=3000,spinner_fps=12,alt=burst,alt_chunks=3:40:footer,pause_every=5,"
            + "recapture_delay=200,ink_live=6,ink_hidden_cursor,appends=10"
        assertList(list, reads: {
            $0.reprintsOnResize = true
            $0.syncBlock = .milliseconds(3000)
            $0.spinnerFPS = 12
            $0.altProgram = .burst
            $0.altChunks = .init(count: 3, gap: .milliseconds(40), footerFirst: true)
            $0.pauseEvery = .seconds(5)
            $0.recaptureDelay = .milliseconds(200)
            $0.inkRows = 6
            $0.inkHidesCursor = true
            $0.appendRate = 10
        })
    }
}
