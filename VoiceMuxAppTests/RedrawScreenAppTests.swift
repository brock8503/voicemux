import UIKit
import XCTest
@testable import VoiceMux

/// What the screen shows across Ink's full clear and reprint at the bottom, and across a full-screen program's entry
/// over a slow link (was RedrawSmoothnessUITests'). They read the redraw log events, the pane probes and the scroll
/// probe's oracle the UI tests read, in process.
@MainActor
final class RedrawScreenAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe

    private static let busyPane = ["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "600"]

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// Ink's full clear and reprint at the bottom of a busy pane: the clear holds the frame on screen (`held=true`,
    /// on time), the hold ends with the output (at quiet or its cap), the top rows never go back (a reprint's screens
    /// start at its first line), and once the frame goes they are the reprint's last screen, in order.
    func testFullClearAtTheBottomShowsOnlyTheFinalScreen() throws {
        let start = Probe.mark()
        // The clear comes 6 s after the attach, so the screen before it is sampled too.
        Probe.launch(redraw: "clear_3j_after=6", panes: [0], environment: Self.busyPane, settle: 0)
        let samples = sampleAcrossTheClear()
        let events = Probe.keptEvents().filter { $0.number > start }
        let after = try XCTUnwrap(Probe.rows(), "no pane rows")

        let cleared = events.last { $0.name == "pane.cleared" }
        let since = cleared?.number ?? .max
        let firstHeld = samples.firstIndex(where: \.isHeld)
        // The sample just before the first held one can catch the reprint's first rows fed in the few milliseconds
        // before main starts the hold, while the layer still shows the frame from before the clear: left out.
        let visible = samples.indices.filter { !samples[$0].isHeld && $0 != (firstHeld ?? 0) - 1 }
        let numbers = visible.compactMap { samples[$0].top.flatMap(Self.lineNumber) }
        let backwards = zip(numbers, numbers.dropFirst()).filter { $0.1 < $0.0 }
        let (topBefore, firstAfter) = Self.release(samples)
        attach(Self.tops(samples) + "\nrows after: \(after)\n\(events)", named: "FullClearAtTheBottom")

        let held = try XCTUnwrap(cleared?["held"], "the clear wasn't seen: \(events.map(\.name))")
        XCTAssertEqual(held, "true", "the clear started no hold: \(cleared?.fields ?? [:])")
        let late = try XCTUnwrap(cleared?["late_ms"].flatMap(Double.init), "no late_ms: \(cleared?.fields ?? [:])")
        XCTAssertLessThanOrEqual(late, 12, "the clear reached main late but held")
        let settled = try XCTUnwrap(
            events.first { $0.name == "redraw.settled" && $0.number > since },
            "no hold settled after the clear: \(events.map(\.name))"
        )
        XCTAssertEqual(settled["cause"], "clear")
        XCTAssertTrue(
            ["quiet", "cap"].contains(settled["ended"]), "the clear's hold didn't end with output: \(settled.fields)"
        )
        XCTAssertLessThan(
            Int(settled["duration_ms"] ?? "") ?? .max, 3000, "the hold outlasted its cap: \(settled.fields)"
        )
        XCTAssertTrue(backwards.isEmpty, "the top row went back, a screen of the reprint showed: \(backwards)")
        XCTAssertTrue(samples.contains(where: \.isHeld), "no held frame was sampled")
        let afterTop = try XCTUnwrap(firstAfter?.top.flatMap(Self.lineNumber), "nothing sampled after the hold")
        let before = try XCTUnwrap(topBefore, "nothing was sampled before the clear")
        XCTAssertGreaterThanOrEqual(afterTop, before, "the screen after the hold isn't the reprint's last")
        let afterNumbers = after.rows.compactMap(Self.lineNumber)
        XCTAssertEqual(afterNumbers.count, after.rows.count, "rows that aren't the pane's lines: \(after.rows)")
        XCTAssertEqual(
            afterNumbers, afterNumbers.first.map { Array($0..<$0 + afterNumbers.count) },
            "the top rows are out of order: \(after.rows)"
        )
    }

    /// Ink's full clear and reprint inside one synchronized update (DEC 2026), with a spinner 12 times a second once
    /// the reprint is done, faster than the quiet window. The update's end says the reprint is done, so the held
    /// frame gives way to the live screen soon after it (`ended=synced`), within 300 ms of the update's last byte
    /// (`from_sync_end_ms`), and no screen of the reprint shows.
    func testASpinnerAfterASynchronizedReprintShowsTheLiveScreenSoon() throws {
        let start = Probe.mark()
        Probe.launch(
            redraw: "clear_3j_after=6,sync_block=1500,spinner_fps=12", panes: [0], environment: Self.busyPane,
            settle: 0
        )
        let samples = sampleAcrossTheClear()
        let events = Probe.keptEvents().filter { $0.number > start }
        let cleared = events.last { $0.name == "pane.cleared" }
        let since = cleared?.number ?? .max
        let visible = samples.filter { !$0.isHeld }.compactMap { $0.top.flatMap(Self.lineNumber) }
        let backwards = zip(visible, visible.dropFirst()).filter { $0.1 < $0.0 }
        attach(Self.tops(samples) + "\n\(events)", named: "SpinnerAfterSynchronizedReprint")

        XCTAssertEqual(cleared?["held"], "true", "the clear started no hold: \(cleared?.fields ?? [:])")
        let settled = try XCTUnwrap(
            events.first { $0.name == "redraw.settled" && $0.number > since },
            "no hold settled after the clear: \(events.map(\.name))"
        )
        XCTAssertEqual(settled["cause"], "clear")
        XCTAssertEqual(settled["ended"], "synced", "the hold didn't end with the update: \(settled.fields)")
        let release = try XCTUnwrap(settled["from_sync_end_ms"].flatMap(Int.init), "no release time: \(settled.fields)")
        XCTAssertLessThan(release, 300, "the held frame outlasted the reprint: \(settled.fields)")
        XCTAssertTrue(backwards.isEmpty, "the top row went back, a screen of the reprint showed: \(backwards)")
    }

    /// Full-screen programs start over a slow link with the tall screen on: the shell's frame keeps its travel until
    /// the program's first frame is on screen. Ghostty's route says alternate screen a frame before the renderer draws
    /// it, and dropping the travel then showed the tall grid's top rows for a frame or two (htop's entry). The scroll
    /// probe watches every frame (`GhosttyScrollFrameOracle`'s `altEntry`) through four entries.
    func testAFullScreenProgramsEntryKeepsTheShellsFrameInPlaceUntilItsFirstFrame() {
        let start = Probe.mark()
        Probe.launch(redraw: "alt=repaint,alt_fps=1,alt_toggle=6", panes: [0], environment: Self.busyPane.merging([
            "VOICEMUX_TALL_SCREEN": "1",
            "VOICEMUX_UI_TEST_SCROLL_PROBE": "1",
            "VOICEMUX_UI_TEST_TMUX_NETWORK": "seed=4,latency=50-400,coalesce=0.3,stall=0.03:1000-2000"
        ]) { $1 })
        let entered = Probe.waitForEvent("clientSize.policy", timeout: 30) { $0.number > start && $0["alt"] == "1" }
        // Three more entries, each a toggle's 12 s apart.
        _ = Probe.waitForEvent("clientSize.policy", since: entered?.number ?? start, timeout: 30) { $0["alt"] == "0" }
        AppHarness.spin(timeout: 36)
        guard let oracle = AXDriver.waitFor("terminal.scroll.oracle", timeout: 5) else {
            return XCTFail("no scroll oracle probe")
        }
        let report = oracle.accessibilityValue ?? ""
        attach(report, named: "scroll-oracle")
        let summary = report.split(separator: "\n").first.map(String.init) ?? ""
        XCTAssertTrue(summary.contains(" altEntry="), "the oracle's report couldn't be read: \(summary)")
        XCTAssertTrue(
            summary.contains(" altEntry=0 "), "the shell's frame moved before the program's first frame:\n\(report)"
        )
    }

    // MARK: Sampling

    /// Samples the screen across `clear_3j_after=6`'s clear, as the UI test does: until about 1.6 s before the clear
    /// (the busy pane streams a line every 100 ms, so its bottom line tells the time), then main is left alone for
    /// 1.9 s over it, then the hold and what follows are sampled for 6 s.
    private func sampleAcrossTheClear() -> [Probe.Sample] {
        var samples: [Probe.Sample] = []
        let gateDeadline = Date().addingTimeInterval(20)
        while Date() < gateDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            guard let rows = Probe.rows() else { continue }
            samples.append(Probe.Sample(time: Date(), isHeld: rows.isHeld, top: rows.rows.first))
            let bottom = (rows.rows.first.flatMap(Self.lineNumber) ?? 0) + rows.length - 1
            if rows.isHeld || bottom >= Self.clearBottomLine - 16 { break }
        }
        AppHarness.spin(timeout: 1.9)
        return samples + Probe.sampleScreens(for: 6)
    }

    /// How a clear's hold let go, from samples across it: the top line before the clear, and the first sample after
    /// the hold.
    private static func release(_ samples: [Probe.Sample]) -> (topBefore: Int?, firstAfter: Probe.Sample?) {
        let lastHeld = samples.lastIndex(where: \.isHeld)
        let firstAfter = lastHeld.flatMap { held in samples[(held + 1)...].first { !$0.isHeld } }
        let topBefore = samples.prefix(while: { !$0.isHeld }).compactMap { $0.top.flatMap(Self.lineNumber) }.max()
        return (topBefore, firstAfter)
    }

    /// The busy pane's bottom line when `clear_3j_after=6` clears it: 600 lines of scrollback, then a line every
    /// 100 ms from soon after the attach.
    private static let clearBottomLine = 650

    /// The number of the simulated pane's line `row` shows (`pane 0 line 12`); nil for any other row.
    private static func lineNumber(_ row: String) -> Int? {
        guard let range = row.range(of: #"line (\d+)"#, options: .regularExpression) else { return nil }
        return Int(row[range].dropFirst("line ".count))
    }

    /// The samples' top lines, `H` for a held frame.
    private static func tops(_ samples: [Probe.Sample]) -> String {
        "tops: " + samples.map { $0.isHeld ? "H" : $0.top.flatMap(lineNumber).map(String.init) ?? "?" }
            .joined(separator: ",")
    }

    private func attach(_ text: String, named name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
