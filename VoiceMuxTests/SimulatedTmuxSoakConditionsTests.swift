import XCTest
@testable import VoiceMux

/// The scroll soak's conditions in the UI tests' tmux server: a slow, uneven link and the programs that redraw a lot.
final class SimulatedTmuxSoakConditionsTests: XCTestCase {
    private func server(_ list: String, lines: Int = 20) -> SimulatedTmuxServer {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        tmux.followsClientSize = true
        tmux.scrollbackLines = lines
        tmux.redraw = .init(list: list)
        _ = tmux.answer("refresh-client -C 40x12")
        return tmux
    }

    // MARK: Network

    func testTheLinkComesFromItsList() throws {
        let link = try XCTUnwrap(SimulatedNetwork(list: "seed=7,latency=50-400,coalesce=0.3,stall=0.03:1000-2000"))
        XCTAssertEqual(link.latency, 50...400)
        XCTAssertEqual(link.coalesce, 0.3)
        XCTAssertEqual(link.stallChance, 0.03)
        XCTAssertEqual(link.stall, 1000...2000)
        XCTAssertNil(SimulatedNetwork(list: "seed=7"), "a seed alone is no slow link")
    }

    func testTheSameSeedGivesTheSameDelays() throws {
        var first = try XCTUnwrap(SimulatedNetwork(list: "seed=42,latency=50-400,stall=0.1:1000-2000"))
        var second = first
        var other = try XCTUnwrap(SimulatedNetwork(list: "seed=43,latency=50-400,stall=0.1:1000-2000"))
        let delays = (0..<200).map { _ in first.delay() }
        XCTAssertEqual(delays, (0..<200).map { _ in second.delay() })
        XCTAssertNotEqual(delays, (0..<200).map { _ in other.delay() })
        let milliseconds = delays.map { Int($0 / .milliseconds(1)) }
        XCTAssertTrue(milliseconds.allSatisfy { (50...400).contains($0) || (1000...2000).contains($0) }, "\(milliseconds)")
        XCTAssertTrue(milliseconds.contains { $0 >= 1000 }, "a tenth of 200 sends stall")
    }

    /// Everything sent arrives in order, much of it several sends to a read.
    func testTheTransportDeliversInOrderAndCoalesces() async throws {
        var tmux = server("ink_live=6,ink_fps=100,ink_stream=50", lines: 0)
        tmux.network = SimulatedNetwork(list: "seed=3,latency=5-30,coalesce=0.5")
        let transport = SimulatedTmuxControlTransport(server: tmux)
        try await transport.start(initialViewport: nil)
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            await transport.close(disposition: .invalidated)
        }
        var reads: [String] = []
        for try await data in transport.receivedBytes {
            reads.append(String(decoding: data, as: UTF8.self))
            if reads.joined().contains("pane 0 line 40\\015") { break }
        }
        timeout.cancel()
        await transport.close(disposition: .invalidated)
        let numbers = reads.joined().components(separatedBy: "pane 0 line ").dropFirst().compactMap {
            Int($0.prefix { $0.isNumber })
        }
        XCTAssertEqual(numbers, Array(1...numbers.count), "out of order")
        XCTAssertTrue(reads.contains { $0.components(separatedBy: "%output").count > 2 }, "no read held two frames")
    }

    // MARK: Workloads

    func testALiveRegionErasesItselfPrintsTheNewLinesAndDrawsAgain() {
        var tmux = server("ink_live=7,ink_fps=10,ink_stream=10")
        let first = tmux.inkFrame(0)
        XCTAssertTrue(first.hasPrefix("%output %0 pane 0 line 21\\015\\012⠋ Working"), first)
        XCTAssertFalse(first.contains("\\033[2K"), "nothing to erase yet: \(first)")
        let second = tmux.inkFrame(1)
        let erase = "\\015" + String(repeating: "\\033[2K\\033[1A", count: 6) + "\\033[2K\\033[G"
        XCTAssertTrue(second.hasPrefix("%output %0 " + erase + "pane 0 line 22\\015\\012⠙ Working"), second)
        XCTAssertEqual(second.components(separatedBy: "\\015\\012").count, 1 + 7, "a line and seven rows: \(second)")
        XCTAssertFalse(tmux.inkRegion(1, rows: 7).joined().contains("line "), "the probe reads `line` as numbered")
    }

    func testALiveRegionThatDrawsItsOwnCursorHidesTheTerminals() {
        var tmux = server("ink_live=6,ink_fps=10,ink_stream=10,ink_hidden_cursor")
        for tick in 0..<2 {
            let frame = tmux.inkFrame(tick)
            XCTAssertTrue(frame.hasPrefix("%output %0 \\033[?25l"), "frame \(tick) shows the cursor: \(frame)")
        }
        var shown = server("ink_live=6,ink_fps=10,ink_stream=10")
        XCTAssertFalse(shown.inkFrame(0).contains("?25l"), "a plain live region hid the cursor")
    }

    func testALiveRegionIsInItsRecaptureBelowTheLines() throws {
        var tmux = server("ink_live=6,ink_fps=10,ink_stream=10", lines: 30)
        tmux.hasPrinted = true
        _ = tmux.inkFrame(0)
        let screen = tmux.answer("capture-pane -p -t %0").components(separatedBy: "\n")
        let line = try XCTUnwrap(screen.firstIndex(of: "pane 0 line 31"), "\(screen)")
        let box = try XCTUnwrap(screen.firstIndex { $0.hasPrefix("╭") }, "\(screen)")
        XCTAssertLessThan(line, box, "the lines are above the region: \(screen)")
        XCTAssertTrue(screen.contains { $0.hasPrefix("╰") }, "\(screen)")
    }

    func testSyncWrapsEveryFrame() {
        var tmux = server("ink_live=5,sync")
        let frame = tmux.inkFrame(0)
        XCTAssertTrue(frame.hasPrefix("%output %0 \\033[?2026h"), frame)
        XCTAssertTrue(frame.hasSuffix("\\033[?2026l\n"), frame)
        var repaint = server("alt=repaint,sync")
        XCTAssertTrue(repaint.alternateFrame(0).contains("\\033[?1049h\\033[H\\033[2J\\033[?2026h\\033[1;1Halt1 ["))
        XCTAssertFalse(repaint.alternateFrame(1).contains("1049h"), "it enters the alternate screen once")
    }

    func testARepaintingProgramRewritesEveryRow() {
        var tmux = server("alt=repaint")
        _ = tmux.alternateFrame(0)
        let frame = tmux.alternateFrame(3)
        XCTAssertEqual(frame.components(separatedBy: "\\033[K").count - 1, 12)
        XCTAssertTrue(frame.contains("\\033[1;1Halt1 ["), frame)
        XCTAssertTrue(tmux.alternatePanes.contains(0))
    }

    func testAnEditorEditsByAddressAfterDrawingItsScreen() {
        var tmux = server("alt=editor")
        XCTAssertTrue(tmux.alternateFrame(0).contains("\\033[1;1Halt1 file"))
        let edit = tmux.alternateFrame(1)
        XCTAssertFalse(edit.contains("alt1 "), "an edit draws only what it changes: \(edit)")
        XCTAssertTrue(edit.contains("\\033[12;1H-- INSERT -- 1"), edit)
    }

    func testAPagerUsesTheOlderModesAndLeavesWithoutAClear() {
        var tmux = server("alt=pager,alt_fps=10,alt_toggle=1")
        let entry = tmux.alternateFrame(0)
        XCTAssertTrue(entry.hasPrefix("%output %0 \\033[?1047h\\033[H\\033[1;1Halt1 page row 1"), entry)
        XCTAssertFalse(entry.contains("2J"), "no clear on entry")
        XCTAssertEqual(tmux.alternateFrame(10), "%output %0 \\033[?1047l\n", "no clear on exit")
        XCTAssertTrue(tmux.alternateFrame(20).contains("\\033[?47h"), "the next run uses mode 47")
    }

    func testABurstEntersAndLeavesInOneOutput() {
        var tmux = server("alt=burst,alt_fps=10,alt_toggle=1")
        let burst = tmux.alternateFrame(0)
        XCTAssertTrue(burst.contains("\\033[?1049h") && burst.hasSuffix("\\033[?1049l\n"), burst)
        XCTAssertEqual(burst.components(separatedBy: "\n").count, 2, "one output")
        XCTAssertEqual(tmux.alternateFrame(1), "")
        XCTAssertFalse(tmux.alternatePanes.contains(0))
    }

    func testAppendsComeAtTheirRateAndARegionClearPrintsTheBottomAgain() {
        var tmux = server("appends=100,region_clear=2", lines: 5)
        let parts = (0..<20).map { tmux.appendPart($0) }
        XCTAssertEqual(tmux.lineCount(of: 0), 5 + 100, "a second of parts")
        XCTAssertTrue(parts[0].hasPrefix("%output %0 pane 0 line 6\\015\\012pane 0 line 7"), parts[0])
        let clear = tmux.regionClear()
        XCTAssertTrue(clear.hasPrefix("%output %0 \\033[10A\\033[Jpane 0 line 96\\015\\012"), clear)
        XCTAssertTrue(clear.hasSuffix("pane 0 line 105\\015\\012\n"), clear)
    }

    func testTheSoakItemsComeFromTheRedrawList() {
        let redraw = SimulatedTmuxServer.Redraw(
            list: "ink_live=12,ink_fps=24,ink_stream=6,alt=pager,alt_fps=20,alt_toggle=4,appends=200,region_clear=3,sync,pause_every=7"
        )
        XCTAssertEqual(redraw.inkRows, 12)
        XCTAssertEqual(redraw.inkFPS, 24)
        XCTAssertEqual(redraw.inkStream, 6)
        XCTAssertEqual(redraw.altProgram, .pager)
        XCTAssertEqual(redraw.altFPS, 20)
        XCTAssertEqual(redraw.altToggle, 4)
        XCTAssertEqual(redraw.appendRate, 200)
        XCTAssertEqual(redraw.regionClearEvery, .seconds(3))
        XCTAssertTrue(redraw.syncFrames)
        XCTAssertEqual(redraw.pauseEvery, .seconds(7))
        XCTAssertEqual(SimulatedTmuxServer.Redraw(list: "ink_live=2").inkRows, 5, "a region has at least five rows")
    }

    func testAProgramTogglesBetweenItsScreenAndTheShell() {
        var tmux = server("alt=repaint,alt_fps=10,alt_toggle=1")
        XCTAssertTrue(tmux.alternateFrame(0).contains("\\033[?1049h"))
        XCTAssertFalse(tmux.alternateFrame(9).contains("1049"))
        XCTAssertTrue(tmux.alternateFrame(10).contains("\\033[?1049l"), "it quits after a second")
        XCTAssertEqual(tmux.alternateFrame(11), "", "and stays quit")
        XCTAssertTrue(tmux.alternateFrame(20).contains("\\033[?1049h"), "then runs again")
    }

    func testAReplayFixtureGivesItsPartsInOrderWithTheirTimes() {
        let parts = SimulatedTmuxServer.replayParts(
            #"{"t": 0, "d": "\\033[2KAbc"}"# + "\n" + #"{"t": 250, "d": "Def\\015\\012"}"# + "\nnot json\n"
        )
        XCTAssertEqual(parts.map(\.at), [.zero, .milliseconds(250)])
        XCTAssertEqual(parts.map(\.data), ["\\033[2KAbc", "Def\\015\\012"])
        XCTAssertTrue(SimulatedTmuxServer.replayParts(atPath: "/nonexistent/fixture.jsonl").isEmpty)
    }
}
