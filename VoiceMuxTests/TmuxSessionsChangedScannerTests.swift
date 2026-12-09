import Foundation
import XCTest

@testable import VoiceMux

/// tmux tells every control client that the server's sessions changed with `%sessions-changed`; the transport's chunks
/// split the line anywhere.
final class TmuxSessionsChangedScannerTests: XCTestCase {
    private func scan(_ chunks: [String]) -> [Int] {
        var scanner = TmuxSessionsChangedScanner()
        return chunks.map { scanner.scan(Data($0.utf8)) }
    }

    /// As tmux 3.8 sends them: a new session's after its window's `%unlinked-window-add`, a killed one's before its
    /// window's `%unlinked-window-close`.
    func testANewAndAKilledSessionAreEachFound() {
        XCTAssertEqual(scan(["%unlinked-window-add @1\n%sessions-changed\n"]), [1])
        XCTAssertEqual(scan(["%sessions-changed\r\n%unlinked-window-close @1\n"]), [1])
    }

    func testABurstInOneChunkIsCounted() {
        XCTAssertEqual(scan(["%sessions-changed\n%output %1 x\n%sessions-changed\n%sessions-changed\n"]), [3])
    }

    func testALineSplitAcrossChunksIsFoundWhenItEnds() {
        XCTAssertEqual(scan(["%output %1 a\n%sessions-ch", "anged", "\n"]), [0, 0, 1])
    }

    func testOnlyTheWholeLineCounts() {
        XCTAssertEqual(scan([
            "%output %0 %sessions-changed\n",
            "%session-changed $1 other\n",
            "%sessions-changed x\n",
            "%sessions-changed",
        ]), [0, 0, 0, 0], "the text inside output, this client's own session changing, more after it, an unended line")
    }

    func testALongLineBeforeItDoesntHideIt() {
        let long = "%output %0 " + String(repeating: "y", count: 5000) + "\n"
        XCTAssertEqual(scan([long + "%sessions-changed\n"]), [1])
        XCTAssertEqual(scan([String(long.dropLast()), "\n%sessions-changed\n"]), [0, 1])
    }
}
