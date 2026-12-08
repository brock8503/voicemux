import Foundation
import XCTest

@testable import VoiceMux

/// tmux tells a window of the attached session closing with `%window-close @<window>`; the transport's chunks split
/// the line anywhere.
final class TmuxWindowCloseScannerTests: XCTestCase {
    private func scan(_ chunks: [String]) -> [[TmuxWindowID]] {
        var scanner = TmuxWindowCloseScanner()
        return chunks.map { scanner.scan(Data($0.utf8)) }
    }

    func testAWindowCloseLineNamesItsWindow() {
        XCTAssertEqual(scan(["%window-close @3\n"]), [[3]])
        XCTAssertEqual(scan(["%session-window-changed $42 @1\n%window-close @12\r\n%output %1 x\n"]), [[12]])
    }

    func testTwoClosesInOneChunkAreBothFound() {
        XCTAssertEqual(scan(["%window-close @0\n%window-close @4\n"]), [[0, 4]])
    }

    func testAWindowCloseLineSplitAcrossChunksIsFoundWhenItEnds() {
        XCTAssertEqual(scan(["%output %1 a\n%window-cl", "ose @", "7", "\n"]), [[], [], [], [7]])
    }

    func testOnlyAWholeWindowCloseLineCounts() {
        XCTAssertEqual(scan([
            "%output %0 %window-close @1\n",
            "%unlinked-window-close @2\n",
            "%window-close @\n",
            "%window-close @3x\n",
            "%window-close @4",
        ]), [[], [], [], [], []], "close text inside output, another session's close, no window, a bad window, an unended line")
    }

    func testALongLineBeforeAWindowCloseDoesntHideIt() {
        let long = "%output %0 " + String(repeating: "y", count: 5000) + "\n"
        XCTAssertEqual(scan([long + "%window-close @9\n"]), [[9]])
        XCTAssertEqual(scan([String(long.dropLast()), "\n%window-close @9\n"]), [[], [9]])
    }
}
