import Foundation
import XCTest

@testable import VoiceMux

/// The order the scanner takes a chunk's events in, a sequence the chunks split coming first, and how long it follows
/// a repaint that never reaches the bottom.
final class TmuxClearScannerOrderTests: XCTestCase {
    /// A switch to the alternate screen split across two chunks comes before a clear later in the second: the clear is
    /// on the alternate screen. A clear split the same way comes before a switch later in the chunk: it counts.
    func testASplitSequenceComesBeforeTheRestOfItsChunk() {
        var scanner = TmuxClearScanner()
        XCTAssertEqual(scanner.scan(Data(#"%output %1 abc\033[?10"#.utf8)), [])
        XCTAssertEqual(scanner.scan(Data(#"49h\033[3J"#.utf8)), [], "the clear came after the switch")
        XCTAssertEqual(scanner.clearsOnAlternateScreen, [1])

        var other = TmuxClearScanner()
        XCTAssertEqual(other.scan(Data(#"%output %2 abc\033[3"#.utf8)), [])
        XCTAssertEqual(other.scan(Data(#"J\033[?1049h\033[3J"#.utf8)), [2], "the split clear came before the switch")
        XCTAssertEqual(other.clearsOnAlternateScreen, [2])
    }

    /// A repaint that moves the cursor `repaintMoveLimit` times without reaching the bottom stops being followed: a
    /// later move to the bottom is no repaint's end.
    func testARepaintStopsBeingFollowedAfterTheMoveLimit() {
        var scanner = TmuxClearScanner()
        scanner.setPaneRows([3: 40])
        _ = scanner.scan(Data(#"%output %3 \033[?1049h\033[H\033[2J"#.utf8))
        let moves = String(repeating: #"\033[2;1Hx"#, count: TmuxClearScanner.repaintMoveLimit)
        _ = scanner.scan(Data((#"%output %3 "# + moves + "\n").utf8))
        XCTAssertEqual(scanner.repaintsReachingBottom, [])
        _ = scanner.scan(Data(#"%output %3 \033[40;1Hend"#.utf8))
        XCTAssertEqual(scanner.repaintsReachingBottom, [], "a repaint past its move limit was still followed")

        var within = TmuxClearScanner()
        within.setPaneRows([3: 40])
        _ = within.scan(Data(#"%output %3 \033[?1049h\033[H\033[2J"#.utf8))
        let fewer = String(repeating: #"\033[2;1Hx"#, count: TmuxClearScanner.repaintMoveLimit - 2)
        _ = within.scan(Data((#"%output %3 "# + fewer + "\n").utf8))
        _ = within.scan(Data(#"%output %3 \033[40;1Hend"#.utf8))
        XCTAssertEqual(within.repaintsReachingBottom, [3])
    }
}
