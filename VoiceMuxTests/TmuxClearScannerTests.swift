import Foundation
import XCTest

@testable import VoiceMux

/// tmux sends a pane's output octal-escaped, so the full clear Ink sends before a reprint (`ESC[3J`, or `ESC[2J`
/// with `ESC[H`) arrives as the text `\033[3J`; the transport's chunks split lines, and the sequence itself, anywhere.
final class TmuxClearScannerTests: XCTestCase {
    private func scan(_ chunks: [String]) -> [[TmuxPaneID]] {
        var scanner = TmuxClearScanner()
        return chunks.map { scanner.scan(Data($0.utf8)) }
    }

    func testAnEraseOfTheHistoryIsAClearOfItsPane() {
        XCTAssertEqual(scan([#"%output %3 \033[3Jpane 3 line 1\015\012"# + "\n"]), [[3]])
    }

    func testAnEraseOfTheScreenWithTheCursorHomeIsAClearInEitherOrder() {
        XCTAssertEqual(scan([#"%output %1 \033[2J\033[H"# + "\n"]), [[1]])
        XCTAssertEqual(scan([#"%output %2 \033[H\033[2J"# + "\n"]), [[2]])
    }

    func testOrdinaryOutputIsNoClear() {
        XCTAssertEqual(scan([
            #"%output %0 \015\033[2Kpane 0 line 4\015\012"# + "\n",
            #"%output %0 \033[2J"# + "\n",
            #"%output %0 \033[H"# + "\n",
            #"%output %0 \134033[3J"# + "\n",
        ]), [[], [], [], []], "an erase of the screen alone, a cursor home alone, or a typed backslash")
    }

    func testOnlyPaneOutputCounts() {
        XCTAssertEqual(scan(["%begin 7 7 1\n" + #"\033[3J"# + "\n%end 7 7 1\n"]), [[]])
    }

    func testExtendedOutputNamesItsPane() {
        XCTAssertEqual(scan([#"%extended-output %12 250 : \033[2J\033[3J\033[H"# + "\n"]), [[12]])
    }

    func testTwoPanesInOneChunkAreEachCleared() {
        XCTAssertEqual(scan([
            #"%output %4 hello\015\012"# + "\n" + #"%output %5 \033[3J"# + "\n"
                + #"%output %4 \033[2J\033[3J\033[H"# + "\n" + #"%output %5 \033[3J"# + "\n",
        ]), [[5, 4]], "each pane once, in the order cleared")
    }

    /// Wherever the chunk ends, in the line's header, in the escape or between the two sequences, the clear is
    /// found once, for its pane.
    func testAClearSplitAnywhereIsFoundOnce() {
        let line = #"%output %21 \033[2J\033[3J\033[H"# + "\n"
        let bytes = Array(line.utf8)
        for cut in 1..<bytes.count {
            var scanner = TmuxClearScanner()
            let first = scanner.scan(Data(bytes[..<cut]))
            let second = scanner.scan(Data(bytes[cut...]))
            XCTAssertEqual(first + second, [21], "cut at \(cut): \(first) then \(second)")
        }
        XCTAssertEqual(scan([#"%output %21 \03"#, "3", #"[3J"# + "\n"]), [[], [], [21]], "in three chunks")
    }

    /// A long line's header is far behind a clear at its end; the scanner keeps the pane, not the line.
    func testAClearAtTheEndOfALongSplitLineKeepsItsPane() {
        let filler = String(repeating: "pane 8 line 1 more of line 1", count: 40)
        XCTAssertEqual(scan([
            "%output %8 " + filler,
            String(repeating: "x", count: 500),
            #"\033[3"#,
            "J\n" + #"%output %9 \033[3"#,
            "J\n",
        ]), [[], [], [], [8], [9]])
    }

    func testANewLineEndsTheKeptPane() {
        let filler = String(repeating: "y", count: 200)
        XCTAssertEqual(scan([
            "%output %8 " + filler,
            "\n%begin 1 1 1\n" + filler,
            #"\033[3J"# + "\n",
        ]), [[], [], []], "the clear is in a command's reply, not pane 8's output")
    }
}
