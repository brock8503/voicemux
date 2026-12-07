import XCTest

@testable import VoiceMux

final class TmuxSwitchOutputScannerTests: XCTestCase {
    private func scan(_ scanner: inout TmuxSwitchOutputScanner, _ text: String) -> TmuxPaneID? {
        scanner.scan(Data(text.utf8))
    }

    /// The pane switched to is watched until its first output, which is found once.
    func testFindsTheFirstOutputOfThePaneSwitchedTo() {
        var scanner = TmuxSwitchOutputScanner()
        XCTAssertNil(scan(&scanner, "%output %3 before\n%window-pane-changed @1 %3\n"))
        XCTAssertEqual(scanner.watched, TmuxPaneID(rawValue: 3))
        XCTAssertNil(scan(&scanner, "%layout-change @1 abcd,83x44,0,0,3 abcd,83x44,0,0,3 *Z\n%output %30 other\n"))
        XCTAssertEqual(scan(&scanner, "%output %3 \\033[2J\\033[Hdrawn\n"), TmuxPaneID(rawValue: 3))
        XCTAssertNil(scanner.watched)
        XCTAssertNil(scan(&scanner, "%output %3 more\n"))
    }

    /// Output from before the switch's notification, in the same chunk, isn't the redraw; output after it is.
    func testOnlyOutputAfterTheSwitchCounts() {
        var scanner = TmuxSwitchOutputScanner()
        XCTAssertEqual(
            scan(&scanner, "%output %5 old\n%window-pane-changed @2 %5\n%extended-output %5 12 : new\n"),
            TmuxPaneID(rawValue: 5)
        )
        var late = TmuxSwitchOutputScanner()
        XCTAssertNil(scan(&late, "%output %5 old\n%window-pane-changed @2 %5\n"))
        XCTAssertEqual(late.watched, TmuxPaneID(rawValue: 5))
    }

    /// A recapture's reply comes in a command's block, not as output: it doesn't end the watch.
    func testARecaptureIsntOutput() {
        var scanner = TmuxSwitchOutputScanner()
        _ = scan(&scanner, "%window-pane-changed @1 %4\n%pause %4\n")
        XCTAssertNil(scan(&scanner, "%begin 1 2 1\nrow one\nrow two, %output %4 inside it\n%end 1 2 1\n"))
        XCTAssertEqual(scanner.watched, TmuxPaneID(rawValue: 4))
    }

    /// A later switch moves the watch to its pane.
    func testALaterSwitchMovesTheWatch() {
        var scanner = TmuxSwitchOutputScanner()
        XCTAssertNil(scan(&scanner, "%window-pane-changed @1 %4\n%window-pane-changed @1 %6\n%output %4 x\n"))
        XCTAssertEqual(scan(&scanner, "%output %6 y\n"), TmuxPaneID(rawValue: 6))
    }

    /// Chunks split lines anywhere: the notification and the header are read whole across them.
    func testLinesSplitAcrossChunks() {
        var scanner = TmuxSwitchOutputScanner()
        XCTAssertNil(scan(&scanner, "%output %1 a\n%window-pane-cha"))
        XCTAssertNil(scan(&scanner, "nged @1 %1"))
        XCTAssertNil(scan(&scanner, "2\n%outp"))
        XCTAssertEqual(scanner.watched, TmuxPaneID(rawValue: 12))
        XCTAssertNil(scan(&scanner, "ut %1"))
        XCTAssertEqual(scan(&scanner, "2 drawn\n"), TmuxPaneID(rawValue: 12))
    }

    /// `%output %1 ` doesn't match pane 12's header, nor a line too long to keep that only carries it further on.
    func testOnlyTheWatchedPanesHeaderAtALinesStartCounts() {
        var scanner = TmuxSwitchOutputScanner()
        _ = scan(&scanner, "%window-pane-changed @1 %1\n")
        XCTAssertNil(scan(&scanner, "%output %12 x\n"))
        XCTAssertNil(scan(&scanner, "%output %2 " + String(repeating: "y", count: 100)))
        XCTAssertNil(scan(&scanner, " %output %1 z\n"), "the start of a line too long to keep isn't one")
        XCTAssertEqual(scan(&scanner, "%output %1 z\n"), TmuxPaneID(rawValue: 1))
    }
}
