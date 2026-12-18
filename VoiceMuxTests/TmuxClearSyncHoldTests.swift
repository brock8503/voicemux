import XCTest
@testable import VoiceMux

/// A held pane's ends of synchronized updates are fed as starts, the same length, in its lines only, a sequence the
/// chunks split included; the hold's end ends the update unless the program is inside one of its own.
final class TmuxClearSyncHoldTests: XCTestCase {
    private let end = #"\033[?2026l"#
    private let start = #"\033[?2026h"#

    func testAHeldPanesEndIsFedAsAStartAndOtherPanesAreLeftAlone() {
        var hold = TmuxClearSyncHold()
        hold.hold([TmuxPaneID(rawValue: 1)])
        let chunk = "%output %1 \(start)reprint\(end)\n%output %2 \(start)x\(end)\n"
        XCTAssertEqual(rewritten(chunk, &hold), "%output %1 \(start)reprint\(start)\n%output %2 \(start)x\(end)\n")
        XCTAssertEqual(
            hold.release(TmuxPaneID(rawValue: 1)), .ended, "the program had ended its update: the hold ends it"
        )
    }

    func testNothingIsRewrittenWithoutAHold() {
        var hold = TmuxClearSyncHold()
        let chunk = "%output %1 \(start)reprint\(end)\n"
        XCTAssertEqual(rewritten(chunk, &hold), chunk)
        XCTAssertNil(hold.release(TmuxPaneID(rawValue: 1)))
    }

    func testAnEndTheChunksSplitIsRewritten() {
        var hold = TmuxClearSyncHold()
        hold.hold([TmuxPaneID(rawValue: 3)])
        let whole = "%output %3 reprint\(end) after\n"
        for cut in 12..<(whole.utf8.count - 1) {
            var split = TmuxClearSyncHold()
            split.hold([TmuxPaneID(rawValue: 3)])
            let bytes = Array(whole.utf8)
            let first = rewritten(String(bytes: bytes[..<cut], encoding: .utf8) ?? "", &split)
            let second = rewritten(String(bytes: bytes[cut...], encoding: .utf8) ?? "", &split)
            XCTAssertEqual(first + second, "%output %3 reprint\(start) after\n", "cut at \(cut)")
        }
    }

    func testALineWhoseHeaderTheChunksSplitIsFollowed() {
        var hold = TmuxClearSyncHold()
        hold.hold([TmuxPaneID(rawValue: 12)])
        let first = rewritten("%output %1", &hold)
        let second = rewritten("2 x\(end)\n", &hold)
        XCTAssertEqual(first + second, "%output %12 x\(start)\n")
    }

    func testAProgramInsideItsOwnUpdateAtTheReleaseEndsItItself() {
        var hold = TmuxClearSyncHold()
        hold.hold([TmuxPaneID(rawValue: 1)])
        _ = rewritten("%output %1 \(start)reprint\(end)\(start)half\n", &hold)
        XCTAssertEqual(hold.release(TmuxPaneID(rawValue: 1)), .open, "the program's own update is open")
        XCTAssertEqual(rewritten("%output %1 rest\(end)\n", &hold), "%output %1 rest\(end)\n", "released: left alone")
    }

    func testAProgramWithNoUpdateOfItsOwnLeavesTheHoldQuiet() {
        var hold = TmuxClearSyncHold()
        hold.hold([TmuxPaneID(rawValue: 1)])
        _ = rewritten("%output %1 reprint\n", &hold)
        XCTAssertEqual(hold.release(TmuxPaneID(rawValue: 1)), .quiet, "the update is only the controller's")
    }

    private func rewritten(_ text: String, _ hold: inout TmuxClearSyncHold) -> String {
        var data = Data(text.utf8)
        hold.rewrite(&data)
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
