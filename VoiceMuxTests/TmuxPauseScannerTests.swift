import Foundation
import XCTest

@testable import VoiceMux

/// tmux pauses a pane that fell behind (`%pause %<pane>`), and the client recaptures it, which can rewrite the pane's
/// history in place; the transport's chunks split the line anywhere.
final class TmuxPauseScannerTests: XCTestCase {
    private func scan(_ chunks: [String]) -> [[TmuxPaneID]] {
        var scanner = TmuxPauseScanner()
        return chunks.map { scanner.scan(Data($0.utf8)) }
    }

    func testAPauseLineNamesItsPane() {
        XCTAssertEqual(scan(["%pause %3\n"]), [[3]])
        XCTAssertEqual(scan(["%begin 1 1 0\n%end 1 1 0\n%pause %12\n%output %12 x\n"]), [[12]])
    }

    func testTwoPausesInOneChunkAreBothFound() {
        XCTAssertEqual(scan(["%pause %0\n%pause %4\n"]), [[0, 4]])
    }

    func testAPauseLineSplitAcrossChunksIsFoundWhenItEnds() {
        XCTAssertEqual(scan(["%output %1 a\n%pa", "use %", "7", "\n"]), [[], [], [], [7]])
    }

    func testOnlyAWholePauseLineCounts() {
        XCTAssertEqual(scan([
            "%output %0 %pause %1\n",
            "%continue %2\n",
            "%pause %\n",
            "%pause %3x\n",
            "%pause %4",
        ]), [[], [], [], [], []], "pause text inside output, another notification, no pane, a bad pane, an unended line")
    }

    /// tmux's continue of a pane, which ends its pause and the client's recapture, in a command's block or not, split
    /// across chunks or not.
    func testAContinueLineNamesItsPane() {
        var scanner = TmuxPauseScanner()
        XCTAssertEqual(scanner.scan(Data("%begin 1 2 1\n%pause %10\n%end 1 2 1\n".utf8)), [10])
        XCTAssertEqual(scanner.continued, [])
        XCTAssertEqual(scanner.scan(Data("%begin 1 3 1\n%continue %10\n%end 1 3 1\n%continue %4\n".utf8)), [])
        XCTAssertEqual(scanner.continued, [10, 4])
        XCTAssertEqual(scanner.scan(Data("%output %1 a\n%cont".utf8)), [])
        XCTAssertEqual(scanner.continued, [])
        XCTAssertEqual(scanner.scan(Data("inue %7\n".utf8)), [])
        XCTAssertEqual(scanner.continued, [7])
        XCTAssertEqual(scanner.scan(Data("%output %0 %continue %1\n%continue %x\n".utf8)), [])
        XCTAssertEqual(scanner.continued, [], "continue text inside output, a bad pane")
    }

    func testALongLineBeforeAPauseDoesntHideIt() {
        let long = "%output %0 " + String(repeating: "y", count: 5000) + "\n"
        XCTAssertEqual(scan([long + "%pause %9\n"]), [[9]])
        XCTAssertEqual(scan([String(long.dropLast()), "\n%pause %9\n"]), [[], [9]])
    }
}
