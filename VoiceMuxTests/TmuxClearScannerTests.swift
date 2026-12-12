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

    /// `clear` and `tput clear` inside tmux (TERM tmux-256color or screen-256color, from bash or zsh alike) send the
    /// terminfo `clear`, a cursor home and an erase to the screen's end, `ESC[H ESC[J`; with xterm's TERM they send
    /// `ESC[3J ESC[H ESC[2J`. Each is a clear.
    func testAShellsClearIsAClearWhateverTheTerm() {
        XCTAssertEqual(scan([#"%output %4 \033[H\033[J"# + "\n"]), [[4]], "clear in tmux")
        XCTAssertEqual(scan([#"%output %4 \033[H\033[0J"# + "\n"]), [[4]], "the erase's parameter spelled out")
        XCTAssertEqual(scan([#"%output %4 \033[3J\033[H\033[2J"# + "\n"]), [[4]], "clear with xterm's TERM")
        XCTAssertEqual(scan([#"%output %4 \033[H"#, #"\033[J"# + "\n"]), [[], [4]], "split between chunks")
    }

    /// An erase to the screen's end from anywhere but the cursor's home leaves the rows above it: a prompt
    /// redrawing its line, or a program clearing below its output.
    func testAnEraseBelowTheCursorElsewhereIsNoClear() {
        XCTAssertEqual(scan([
            #"%output %4 \015\033[J$ "# + "\n",
            #"%output %4 \033[J\033[H"# + "\n",
            #"%output %4 \033[5;1H\033[J"# + "\n",
            #"%output %4 \033[H\033[1J"# + "\n"
        ]), [[], [], [], []])
    }

    func testOrdinaryOutputIsNoClear() {
        XCTAssertEqual(scan([
            #"%output %0 \015\033[2Kpane 0 line 4\015\012"# + "\n",
            #"%output %0 \033[2J"# + "\n",
            #"%output %0 \033[H"# + "\n",
            #"%output %0 \134033[3J"# + "\n"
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
                + #"%output %4 \033[2J\033[3J\033[H"# + "\n" + #"%output %5 \033[3J"# + "\n"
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
            "J\n"
        ]), [[], [], [], [8], [9]])
    }

    func testANewLineEndsTheKeptPane() {
        let filler = String(repeating: "y", count: 200)
        XCTAssertEqual(scan([
            "%output %8 " + filler,
            "\n%begin 1 1 1\n" + filler,
            #"\033[3J"# + "\n"
        ]), [[], [], []], "the clear is in a command's reply, not pane 8's output")
    }

    // MARK: The alternate screen

    /// A full-screen program's entry repaint (`ESC[H ESC[2J` on its alternate screen) isn't Ink's full clear, and
    /// neither is any clear while the pane is on its alternate screen, whichever DEC mode put it there.
    func testAClearOnTheAlternateScreenIsNoClearInEachMode() {
        for mode in ["1049", "1047", "47"] {
            XCTAssertEqual(scan([
                #"%output %3 \033[?"# + mode + #"h\033[H\033[2J"# + "\n",
                #"%output %3 \033[3J\033[2J\033[H"# + "\n",
                #"%output %3 \033[?"# + mode + #"l"# + "\n",
                #"%output %3 \033[H\033[2J"# + "\n"
            ]), [[], [], [], [3]], "mode \(mode)")
        }
    }

    /// In one burst the last switch wins: a program that enters, clears and leaves in one chunk leaves no clear,
    /// and a clear after it left counts. Another pane keeps its own screen.
    func testEnteringAndLeavingInOneBurstCountsOnlyTheClearsOnTheMainScreen() {
        XCTAssertEqual(scan([
            #"%output %1 \033[?1049h\033[H\033[2Jvim\033[?1049l"# + "\n",
            #"%output %1 \033[?1049h\033[2J\033[H\033[?1049l\033[H\033[2J"# + "\n",
            #"%output %1 \033[?1049h"# + "\n" + #"%output %2 \033[3J"# + "\n" + #"%output %1 \033[3J"# + "\n"
        ]), [[], [1], [2]])
    }

    /// A switch inside a synchronized update counts as any other: tmux sends the bytes as they are.
    func testASwitchInsideASynchronizedUpdateCounts() {
        XCTAssertEqual(scan([
            #"%output %5 \033[?2026h\033[?1049h\033[H\033[2J\033[?2026l"# + "\n",
            #"%output %5 \033[?2026h\033[?1049l\033[?2026l\033[3J"# + "\n"
        ]), [[], [5]])
    }

    /// A switch the chunks split is still seen.
    func testASwitchSplitAnywhereIsSeen() {
        let line = #"%output %8 \033[?1049h\033[H\033[2J"# + "\n"
        let bytes = Array(line.utf8)
        for cut in 1..<bytes.count {
            var scanner = TmuxClearScanner()
            let first = scanner.scan(Data(bytes[..<cut]))
            let second = scanner.scan(Data(bytes[cut...]))
            XCTAssertEqual(first + second, [], "cut at \(cut): \(first) then \(second)")
        }
    }

    /// A pause drops the pane's output until the recapture, vim's leave among it: the pane then follows tmux's word,
    /// not the switch its output last showed, so Claude Code's clears there count again.
    func testAPausedPaneFollowsTmuxsWord() {
        var scanner = TmuxClearScanner()
        XCTAssertEqual(scanner.scan(Data((#"%output %2 \033[?1049h"# + "\n").utf8)), [])
        scanner.seedAlternateScreens([2: false])
        XCTAssertEqual(scanner.scan(Data((#"%output %2 \033[3J"# + "\n").utf8)), [], "the output's switch holds")

        scanner.followTmux(2)
        XCTAssertEqual(
            scanner.scan(Data((#"%output %2 \033[3J"# + "\n").utf8)),
            [2], "tmux says it's on its main screen"
        )

        // tmux still has it on its alternate screen: its word is taken the same way.
        XCTAssertEqual(scanner.scan(Data((#"%output %3 \033[?1049h"# + "\n").utf8)), [])
        scanner.seedAlternateScreens([3: true])
        scanner.followTmux(3)
        XCTAssertEqual(scanner.scan(Data((#"%output %3 \033[3J"# + "\n").utf8)), [])
        // And once tmux's later answer drops it, as the monitor seeds it.
        scanner.seedAlternateScreens([3: false])
        XCTAssertEqual(scanner.scan(Data((#"%output %3 \033[3J"# + "\n").utf8)), [3])
    }

    /// A pane already on its alternate screen when the client attached is known from tmux (`#{alternate_on}`); a
    /// pane whose output has switched screens is followed from it, whatever tmux's word.
    func testTheSeedFromTmuxCountsUntilTheOutputSwitches() {
        var scanner = TmuxClearScanner()
        XCTAssertEqual(scanner.scan(Data((#"%output %2 \033[?1049h"# + "\n").utf8)), [])
        scanner.seedAlternateScreens([1: true, 2: false, 3: false])
        XCTAssertEqual(
            scanner.scan(Data((#"%output %1 \033[H\033[2J"# + "\n").utf8)),
            [], "seeded on the alternate screen"
        )
        XCTAssertEqual(
            scanner.scan(Data((#"%output %2 \033[H\033[2J"# + "\n").utf8)),
            [], "the output's switch is newer"
        )
        XCTAssertEqual(scanner.clearsOnAlternateScreen, [2], "the clear it didn't count is noted")
        XCTAssertEqual(scanner.scan(Data((#"%output %3 \033[H\033[2J"# + "\n").utf8)), [3])

        scanner.forget(1)
        XCTAssertEqual(scanner.scan(Data((#"%output %1 \033[3J"# + "\n").utf8)), [1], "a pane gone is forgotten")
    }

    /// A pane tmux hasn't answered for yet, and whose output hasn't switched screens, counts its clears: an answer
    /// that is late or never comes must not leave Claude Code's full clears unheld. Only a pane known to be on its
    /// alternate screen leaves them out.
    func testAPaneWithNoWordFromTmuxCountsItsClears() {
        var scanner = TmuxClearScanner()
        XCTAssertEqual(scanner.scan(Data((#"%output %1 \033[2J\033[3J\033[H"# + "\n").utf8)), [1])
        scanner.seedAlternateScreens([2: true])
        XCTAssertEqual(scanner.scan(Data((#"%output %1 \033[3J"# + "\n").utf8)), [1], "another pane's answer")
        XCTAssertEqual(
            scanner.scan(Data((#"%output %2 \033[H\033[2J"# + "\n").utf8)),
            [], "known on its alternate screen"
        )
        scanner.seedAlternateScreens([2: false])
        XCTAssertEqual(scanner.scan(Data((#"%output %2 \033[3J"# + "\n").utf8)), [2])
    }

    // MARK: A full-screen program's repaint

    private func reaching(_ scanner: inout TmuxClearScanner, _ line: String) -> [TmuxPaneID] {
        _ = scanner.scan(Data((line + "\n").utf8))
        return scanner.repaintsReachingBottom
    }

    /// Rows `from` through `to`, each placed by a cursor address, as a full-screen program draws them.
    private func rows(_ first: Int, _ last: Int) -> String {
        (first...last).map { #"\033["# + "\($0)" + #";1Hrow "# + "\($0)" }.joined()
    }

    /// After a clear on its alternate screen, the program's repaint is whole once its cursor reaches the pane's last
    /// two rows, however the network split it into parts: vim ends with its status row and leaves the empty command
    /// row under it alone. Once a clear, and the moves before it don't count.
    func testARepaintIsWholeOnceItReachesTheBottom() {
        var scanner = TmuxClearScanner()
        scanner.setPaneRows([2: 8, 3: 8])
        XCTAssertEqual(reaching(&scanner, #"%output %2 \033[?1049h\033[8;1Hold status"#), [], "before any clear")
        XCTAssertEqual(reaching(&scanner, #"%output %2 \033[H\033[2J"# + rows(1, 3)), [])
        XCTAssertEqual(scanner.clearsOnAlternateScreen, [2])
        XCTAssertEqual(reaching(&scanner, #"%output %3 "# + rows(1, 8)), [], "another pane's rows")
        XCTAssertEqual(reaching(&scanner, #"%output %2 "# + rows(4, 6)), [])
        XCTAssertEqual(reaching(&scanner, #"%output %2 \033[7;1H[No Name]\033[2;3H"#), [2], "the status row")
        XCTAssertEqual(reaching(&scanner, #"%output %2 \033[8;1H:"#), [], "once a repaint")

        XCTAssertEqual(reaching(&scanner, #"%output %2 \033[8;1Hold\033[H\033[2J"# + rows(1, 8)), [2],
                       "a clear and its bottom in one chunk, the bottom before it aside")
        XCTAssertEqual(
            reaching(&scanner, #"%output %2 \033[H\033[J\033[1;1H[No Name]\033[2;1H1\033[3;4H2\015\0123\015\0124"#),
            []
        )
        XCTAssertEqual(
            reaching(&scanner, #"%output %2 \015\012\033[7;4H[No Name]"#),
            [2], "rows drawn by line feeds, as vim does"
        )
    }

    /// A program that draws its footer first, then its body, reaches its last row before most of its moves: the
    /// repaint isn't whole there, but once its body reaches the bottom.
    func testAFooterDrawnBeforeTheBodyIsNotTheRepaintsEnd() {
        var scanner = TmuxClearScanner()
        scanner.setPaneRows([5: 8])
        XCTAssertEqual(reaching(&scanner, #"%output %5 \033[?1049h\033[H\033[2J\033[8;1HF1 Help"# + rows(1, 2)), [])
        XCTAssertEqual(reaching(&scanner, #"%output %5 "# + rows(3, 6)), [])
        XCTAssertEqual(reaching(&scanner, #"%output %5 \033[7;1Hlast of the body"#), [5])
    }

    /// Only a cursor address or a line feed moves the cursor: `ESC[<row>H`, `ESC[<row>;<col>H` or `f`, or one the
    /// chunk cuts off after its row. A colour (`ESC[33;1m` on a 33-row pane) isn't one.
    func testOnlyACursorAddressToTheBottomCounts() {
        var scanner = TmuxClearScanner()
        scanner.setPaneRows([4: 33])
        let clear = #"%output %4 \033[?1049h\033[H\033[2J"# + rows(1, 30)
        for (address, counts) in [
            (#"\033[33;1m"#, false), (#"\033[3;1H"#, false), (#"\033[31;1m"#, false),
            (#"\033[32;1H"#, true), (#"\033[33H"#, true), (#"\033[33;12f"#, true), (#"\033[33;1H"#, true),
            (#"\015\012\015\012"#, true)
        ] {
            XCTAssertEqual(reaching(&scanner, clear + address).isEmpty, !counts, address)
            _ = reaching(&scanner, #"%output %4 \033[?1049l"#)
        }
        _ = scanner.scan(Data((clear + #"\033[33;1"#).utf8))
        XCTAssertEqual(scanner.repaintsReachingBottom, [4], "cut off after the row by the chunk's end")
    }

    /// A repaint stops being followed when its pane leaves the alternate screen, is paused or goes; a pane whose
    /// height isn't known is never followed.
    func testARepaintStopsBeingWatchedWhenItsScreenGoes() {
        var scanner = TmuxClearScanner()
        scanner.setPaneRows([6: 10])
        _ = reaching(&scanner, #"%output %6 \033[?1049h\033[H\033[2J"# + rows(1, 7))
        XCTAssertEqual(reaching(&scanner, #"%output %6 \033[?1049l\033[10;1H"#), [], "left its alternate screen")
        _ = reaching(&scanner, #"%output %6 \033[?1049h\033[H\033[2J"# + rows(1, 7))
        scanner.followTmux(6)
        XCTAssertEqual(reaching(&scanner, #"%output %6 \033[10;1H"#), [], "paused")
        _ = reaching(&scanner, #"%output %7 \033[?1049h\033[H\033[2J"# + rows(1, 7))
        XCTAssertEqual(reaching(&scanner, #"%output %7 \033[10;1H"#), [], "no height for pane 7")
    }
}
