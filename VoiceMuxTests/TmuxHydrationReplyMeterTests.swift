@testable import VoiceMux
import XCTest

final class TmuxHydrationReplyMeterTests: XCTestCase {
    private let start = ContinuousClock.now
    private let hydrate = "display-message -p -t %0 '#{pane_id}' ; capture-pane -p -e -E -1 -S - -t %0 ; "
        + "capture-pane -p -e -a -q -t %0 ; capture-pane -p -e -t %0 ; capture-pane -p -P -C -t %0\n"

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }

    private func scan(
        _ meter: inout TmuxHydrationReplyMeter, _ text: String, at milliseconds: Int
    ) -> (reports: [TmuxHydrationReplyMeter.Report], firstOutputs: [TmuxHydrationReplyMeter.FirstOutput]) {
        meter.scan(Data(text.utf8), at: at(milliseconds))
    }

    func testCommandsAreNamedByTheirCaptureFlags() {
        let pane = TmuxPaneID(rawValue: 12)
        XCTAssertEqual(TmuxHydrationReplyMeter.command("capture-pane -p -e -E -1 -S - -t %12").part, .history)
        XCTAssertEqual(TmuxHydrationReplyMeter.command("capture-pane -p -e -a -q -t %12").part, .savedScreen)
        XCTAssertEqual(TmuxHydrationReplyMeter.command("capture-pane -p -e -t %12").part, .screen)
        XCTAssertEqual(TmuxHydrationReplyMeter.command("capture-pane -p -P -C -t %12").part, .pending)
        XCTAssertEqual(TmuxHydrationReplyMeter.command("capture-pane -p -t %12").pane, pane)
        XCTAssertEqual(TmuxHydrationReplyMeter.command("list-windows -F '#{window_id}'"), .init(part: nil, pane: nil))
    }

    func testAHydrationReportsEachCaptureAndTheOutputAroundIt() {
        var meter = TmuxHydrationReplyMeter()
        meter.noteOutbound(Data(hydrate.utf8))

        XCTAssertTrue(scan(&meter, "%begin 1 5 1\n%0\n%end 1 5 1\n", at: 0).reports.isEmpty)
        // History: two lines, 6 + 5 bytes with their newlines.
        XCTAssertTrue(scan(&meter, "%begin 1 6 1\nhello\nwide\n%end 1 6 1\n", at: 10).reports.isEmpty)
        // Output of the pane while the captures are out counts against it; another pane's does not.
        _ = scan(&meter, "%output %0 abc\n%output %3 other\n", at: 20)
        XCTAssertTrue(scan(&meter, "%begin 1 7 1\n%end 1 7 1\n", at: 30).reports.isEmpty)
        XCTAssertTrue(scan(&meter, "%begin 1 8 1\none\ntwo\nsix\n%end 1 8 1\n", at: 40).reports.isEmpty)
        // The pending capture arrives split across two chunks.
        XCTAssertTrue(scan(&meter, "%begin 1 9 1\n\\033[", at: 50).reports.isEmpty)
        let pending = scan(&meter, "1m\n%end 1 9 1\n", at: 60)

        XCTAssertEqual(pending.reports, [
            .init(
                pane: TmuxPaneID(rawValue: 0),
                historyBytes: 11, historyLines: 2,
                savedScreenBytes: 0,
                screenBytes: 12, screenLines: 3,
                pendingBytes: 8,
                outputLines: 1, outputBytes: 15,
                spanMilliseconds: 50
            )
        ])
        XCTAssertTrue(pending.firstOutputs.isEmpty)

        let after = scan(&meter, "%output %3 x\n%extended-output %0 7 : later\n%output %0 again\n", at: 85)
        XCTAssertEqual(after.firstOutputs, [.init(pane: TmuxPaneID(rawValue: 0), bytes: 30, afterMilliseconds: 25)])
        XCTAssertTrue(after.reports.isEmpty)
    }

    func testBlocksNotFlaggedAsTheClientsDoNotTakeACommand() {
        var meter = TmuxHydrationReplyMeter()
        // The greeting answers no command of this client's.
        _ = scan(&meter, "%begin 1 1 0\n%end 1 1 0\n", at: 0)
        meter.noteOutbound(Data("capture-pane -p -P -C -t %4\n".utf8))
        _ = scan(&meter, "%begin 1 2 0\nnot ours\n%end 1 2 0\n", at: 5)

        let reports = scan(&meter, "%begin 1 3 1\nab\n%end 1 3 1\n", at: 10).reports

        XCTAssertEqual(reports, [.init(pane: TmuxPaneID(rawValue: 4), pendingBytes: 3)])
    }

    func testAnErrorRecordsNothingAndKeepsTheNextCommandsInStep() {
        var meter = TmuxHydrationReplyMeter()
        meter.noteOutbound(Data("capture-pane -p -e -t %2 ; capture-pane -p -P -C -t %2\n".utf8))

        _ = scan(&meter, "%begin 1 4 1\ncan't find pane\n%error 1 4 1\n", at: 0)
        let reports = scan(&meter, "%begin 1 5 1\n%end 1 5 1\n", at: 7).reports

        XCTAssertEqual(reports, [
            .init(pane: TmuxPaneID(rawValue: 2), pendingBytes: 0)
        ])
    }

    func testACommandWithBrokenUTF8StillTakesAReply() {
        var meter = TmuxHydrationReplyMeter()
        meter.noteOutbound(Data("send-keys -l -t %1 ".utf8) + Data([0xE2, 0x82]) + Data("\n".utf8))
        meter.noteOutbound(Data("capture-pane -p -P -C -t %1\n".utf8))

        _ = scan(&meter, "%begin 1 2 1\n%end 1 2 1\n", at: 0)
        let reports = scan(&meter, "%begin 1 3 1\nz\n%end 1 3 1\n", at: 1).reports

        XCTAssertEqual(reports, [.init(pane: TmuxPaneID(rawValue: 1), pendingBytes: 2)])
    }

    func testAQuotedOrEscapedSemicolonStaysInItsCommand() {
        let line = #"rename-window -t @1 'a ; b' ; display-message "x ; y" ; send -l \; ; c"#
        XCTAssertEqual(
            TmuxHydrationReplyMeter.commands(in: line),
            [#"rename-window -t @1 'a ; b'"#, #"display-message "x ; y""#, #"send -l \;"#, "c"]
        )

        var meter = TmuxHydrationReplyMeter()
        meter.noteOutbound(Data("rename-window -t @1 'a ; b' ; capture-pane -p -P -t %1\n".utf8))
        _ = scan(&meter, "%begin 1 2 1\n%end 1 2 1\n", at: 0)
        let reports = scan(&meter, "%begin 1 3 1\nzz\n%end 1 3 1\n", at: 4).reports

        XCTAssertEqual(reports, [.init(pane: TmuxPaneID(rawValue: 1), pendingBytes: 3)])
    }

    func testAFailedPendingCaptureStartsThePanesNextHydrationAfresh() {
        var meter = TmuxHydrationReplyMeter()
        let hydrate = "capture-pane -p -e -t %2 ; capture-pane -p -P -C -t %2\n"
        meter.noteOutbound(Data(hydrate.utf8))
        _ = scan(&meter, "%begin 1 4 1\nscreen\n%end 1 4 1\n", at: 0)
        _ = scan(&meter, "%begin 1 5 1\nno pane\n%error 1 5 1\n%output %2 later\n", at: 10)

        meter.noteOutbound(Data(hydrate.utf8))
        _ = scan(&meter, "%begin 1 6 1\nab\n%end 1 6 1\n", at: 100)
        let reports = scan(&meter, "%begin 1 7 1\n%end 1 7 1\n", at: 103).reports

        XCTAssertEqual(reports, [
            .init(pane: TmuxPaneID(rawValue: 2), screenBytes: 3, screenLines: 1, pendingBytes: 0, spanMilliseconds: 3)
        ])
    }
}
