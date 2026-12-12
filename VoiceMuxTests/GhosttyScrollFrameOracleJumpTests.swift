import XCTest
@testable import VoiceMux

/// A jump's report says where the picture went from and to, so one that left it on the same line reads as no move.
final class GhosttyScrollFrameOracleJumpTests: XCTestCase {
    private typealias Frame = GhosttyScrollFrame

    private func frames(_ line: Int, count: Int, start: Double, region: Frame.Region) -> [Frame] {
        (0..<count).map { index in
            Frame(
                time: start + Double(index) / 60, topLine: line, fromTop: Double(line), region: region,
                blankRows: 0, visibleRows: 44
            )
        }
    }

    private func jumpToBottomDetails(_ frames: [Frame]) -> [String] {
        var oracle = GhosttyScrollFrameOracle()
        for frame in frames { oracle.observe(frame) }
        oracle.finish()
        return oracle.violations.filter { $0.kind == .jumpToBottom }.map(\.detail)
    }

    func testAJumpToTheBottomSaysWhereItWent() {
        let details = jumpToBottomDetails(
            frames(500, count: 40, start: 10, region: .history) + frames(958, count: 20, start: 11, region: .bottom)
        )
        XCTAssertEqual(details, ["from history line 500 to line 958"])
    }

    func testAJumpToTheBottomOnTheSameLineSaysSo() {
        let details = jumpToBottomDetails(
            frames(1281, count: 40, start: 10, region: .history) + frames(1281, count: 20, start: 11, region: .bottom)
        )
        XCTAssertEqual(details, ["from history line 1281 to line 1281"])
    }
}
