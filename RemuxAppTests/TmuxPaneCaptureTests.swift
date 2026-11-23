import XCTest

@testable import Remux

final class TmuxPaneCaptureTests: XCTestCase {
    func testCaptureCommandClampsLinesAndJoinsWrapped() {
        XCTAssertEqual(TmuxPaneCapture.command(paneID: 3, lines: 40), "capture-pane -p -J -t %3 -S -40")
        XCTAssertEqual(TmuxPaneCapture.command(paneID: 3, lines: 0), "capture-pane -p -J -t %3 -S -1")
        XCTAssertEqual(TmuxPaneCapture.command(paneID: 3, lines: 9999), "capture-pane -p -J -t %3 -S -500")
    }

    func testTrimKeepsTailOnLineBoundary() {
        let text = (1...2000).map { "line \($0)" }.joined(separator: "\n")
        let (out, truncated) = TmuxPaneCapture.trimmed(text)
        XCTAssertTrue(truncated)
        XCTAssertLessThanOrEqual(out.utf8.count, 4096)
        XCTAssertTrue(out.hasSuffix("line 2000"))
        XCTAssertTrue(out.hasPrefix("line "))
    }

    func testCaptureCapDoesNotSplitMultibyteCharacter() {
        let text = String(repeating: "a", count: 4095) + "é…"
        let (out, truncated) = TmuxPaneCapture.trimmed(text)
        XCTAssertTrue(truncated)
        XCTAssertLessThanOrEqual(out.utf8.count, 4096)
        XCTAssertFalse(out.contains("\u{FFFD}"))
        XCTAssertTrue(out.hasSuffix("é…"))
    }

    func testTrimStripsTrailingBlankLines() {
        let (out, truncated) = TmuxPaneCapture.trimmed("a\nb\n\n\n")
        XCTAssertEqual(out, "a\nb")
        XCTAssertFalse(truncated)
    }
}
