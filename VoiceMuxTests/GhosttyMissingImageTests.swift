import GhosttyKit
import XCTest
@testable import VoiceMux

final class GhosttyMissingImageTests: XCTestCase {
    /// The native box's columns are 32-bit: their end is added once they are Int, so a box at the far edge of that
    /// range can't overflow the sum.
    func testANativeBoxBecomesTheViewportsRowsAndColumns() {
        var box = ghostty_terminal_missing_image_s()
        box.image_id = 23
        box.col = 4
        box.row = 2
        box.cols = 10
        box.rows = 3

        XCTAssertEqual(
            GhosttyMissingImage(box, topOverscanRows: 5),
            GhosttyMissingImage(imageID: 23, row: 7, columns: 4..<14, rowCount: 3)
        )

        box.col = .max
        box.cols = 2
        XCTAssertEqual(
            GhosttyMissingImage(box, topOverscanRows: 0).columns,
            Int(UInt32.max)..<Int(UInt32.max) + 2
        )
    }
}
