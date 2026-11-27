import XCTest

@testable import VoiceMux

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

    func testTrimTreatsWhitespaceOnlyTrailingLinesAsBlank() {
        let (out, truncated) = TmuxPaneCapture.trimmed("a\nb  \n   \n\t \n  ")
        XCTAssertEqual(out, "a\nb  ", "whitespace-only lines go; trailing spaces on a real line stay")
        XCTAssertFalse(truncated)
        XCTAssertEqual(TmuxPaneCapture.trimmed("  \n\t\n").text, "")
        let (counted, cut) = TmuxPaneCapture.trimmed("l1\nl2\nl3\n   \n \n", lines: 2)
        XCTAssertEqual(counted, "l2\nl3", "blank-looking lines don't use up the line count")
        XCTAssertTrue(cut)
    }

    func testTrimKeepsOnlyLastRequestedLines() {
        let text = (1...30).map { "l\($0)" }.joined(separator: "\n") + "\n\n\n"
        let (out, truncated) = TmuxPaneCapture.trimmed(text, lines: 5)
        XCTAssertEqual(out, "l26\nl27\nl28\nl29\nl30")
        XCTAssertTrue(truncated)
        XCTAssertEqual(TmuxPaneCapture.trimmed("a\nb", lines: 5).text, "a\nb")
    }

    func testTrimSkipsContinuationBytesWhenCutLandsMidScalar() {
        // 6000 bytes of 3-byte scalars; the cut at byte 1904 is inside one.
        let text = String(repeating: "…", count: 2000)
        let (out, truncated) = TmuxPaneCapture.trimmed(text)
        XCTAssertTrue(truncated)
        XCTAssertLessThanOrEqual(out.utf8.count, 4096)
        XCTAssertFalse(out.contains("\u{FFFD}"))
        XCTAssertEqual(out, String(repeating: "…", count: 1365))
    }

    func testTrimSingleOverlongLineWithoutNewline() {
        let (out, truncated) = TmuxPaneCapture.trimmed(String(repeating: "z", count: 5000))
        XCTAssertTrue(truncated)
        XCTAssertEqual(out, String(repeating: "z", count: 4096))
    }

    func testTrimCutExactlyOnLineStartKeepsThatLine() {
        let tail = "first\n" + String(repeating: "b", count: 4090)
        let (out, truncated) = TmuxPaneCapture.trimmed("xxxx\n" + tail)
        XCTAssertTrue(truncated)
        XCTAssertEqual(out, tail)
    }

    func testTrimCutInsideLineDropsToLaterLine() {
        let l2 = String(repeating: "b", count: 4000)
        let l3 = String(repeating: "c", count: 80)
        let (out, truncated) = TmuxPaneCapture.trimmed(String(repeating: "a", count: 50) + "\n" + l2 + "\n" + l3)
        XCTAssertTrue(truncated)
        XCTAssertEqual(out, l2 + "\n" + l3)
    }
}
