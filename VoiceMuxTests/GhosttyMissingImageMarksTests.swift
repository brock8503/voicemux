import UIKit
import XCTest

@testable import VoiceMux

@MainActor
final class GhosttyMissingImageMarksTests: XCTestCase {
    /// A picture's box covers its placeholder cells, from its first column and row.
    func testAMarkCoversThePicturesCells() {
        let frames = GhosttyMissingImageMarks.frames(
            of: [GhosttyMissingImage(imageID: 12, row: 1, columns: 4..<16, rowCount: 3)],
            cellSize: CGSize(width: 8, height: 17)
        )
        XCTAssertEqual(frames, [CGRect(x: 32, y: 17, width: 96, height: 51)])
        XCTAssertEqual(
            GhosttyMissingImageMarks.frames(
                of: [GhosttyMissingImage(imageID: 1, row: 0, columns: 3..<3, rowCount: 1)],
                cellSize: CGSize(width: 8, height: 17)
            ),
            [],
            "an empty box gets no mark"
        )
    }

    /// One centred label per lost picture, in the colour given; the labels go when the pictures do.
    func testMarksFollowThePictures() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let marks = GhosttyMissingImageMarks(host: host)
        marks.color = .red
        marks.show([CGRect(x: 0, y: 0, width: 200, height: 60), CGRect(x: 0, y: 100, width: 200, height: 60)])
        func labelsShown() -> [UILabel] { host.subviews.flatMap(\.subviews).compactMap { $0 as? UILabel } }
        var labels = labelsShown()
        XCTAssertEqual(labels.count, 2)
        XCTAssertEqual(labels.first?.text, "Picture not received · run again")
        XCTAssertEqual(labels.first?.textAlignment, .center)
        XCTAssertEqual(labels.first?.textColor, .red)
        XCTAssertEqual(labels.last?.frame, CGRect(x: 4, y: 100, width: 192, height: 60))

        marks.show([CGRect(x: 0, y: 0, width: 200, height: 60)])
        labels = labelsShown()
        XCTAssertEqual(labels.count, 1)
        marks.show([])
        XCTAssertTrue(labelsShown().isEmpty)

        // The surface view sets its sublayers to its bounds: the container takes that, the labels keep theirs.
        marks.show([CGRect(x: 0, y: 0, width: 200, height: 60)])
        for sublayer in host.layer.sublayers ?? [] { sublayer.frame = host.bounds }
        XCTAssertEqual(labelsShown().first?.frame, CGRect(x: 4, y: 0, width: 192, height: 60))
    }
}
