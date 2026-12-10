import XCTest
@testable import VoiceMux

/// A pane shows once its renderer publishes a frame at the surface's size. A frame a pixel off, which the renderer
/// draws when a frame's points times the scale floor one short, still shows; any other size waits.
final class TerminalPaneFirstFrameMatchTests: XCTestCase {
    private let surface = GhosttySurfaceDisplayMetrics(contentScale: 3, pixelWidth: 1260, pixelHeight: 5628)

    func testAFrameAtTheSurfacesSizeMatchesExactly() {
        XCTAssertEqual(TerminalPaneRenderer.firstFrameMatch(width: 1260, height: 5628, expected: surface), .exact)
    }

    /// The blank panes: a 1260 x 5627 frame for a 1260 x 5628 surface.
    func testAFrameAPixelShortOrOverShows() {
        for (width, height) in [(1260, 5627), (1259, 5628), (1261, 5629), (1259, 5627)] {
            XCTAssertEqual(
                TerminalPaneRenderer.firstFrameMatch(width: width, height: height, expected: surface),
                .withinAPixel, "\(width)x\(height)"
            )
        }
    }

    /// A frame drawn for another size, a row or a column away, is not the first frame at this one.
    func testAFrameARowOrAColumnOffDoesNotMatch() {
        for (width, height) in [(1260, 5561), (1225, 5628), (1260, 5626), (1262, 5628)] {
            XCTAssertNil(
                TerminalPaneRenderer.firstFrameMatch(width: width, height: height, expected: surface),
                "\(width)x\(height)"
            )
        }
    }
}
