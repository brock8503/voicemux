import XCTest
@testable import VoiceMux

/// The scroll probe reads no picture before the renderer's first frame: as a tall-grid session opens, the terminal
/// already has its rows while its layer has none, and those rows read as a frame showed the grid's top before its
/// travel, which no frame did.
final class GhosttyPublishedFrameRowsTests: XCTestCase {
    func testNoRowsAreReadWhileTheScreenShowsNoFrame() {
        var reads = 0
        let read: (GhosttySurfaceScrollState?) -> [String]? = { _ in
            reads += 1
            return ["line 558"]
        }
        var shown = GhosttyPublishedFrameRows<[String]>()
        XCTAssertNil(shown.rows(hasPicture: false, read: read), "the terminal's rows read as a picture with none")
        XCTAssertEqual(reads, 0)

        let drawn = GhosttySurfaceScrollState(total: 640, offset: 557, len: 83, cellOffset: 0)
        shown.framePublished(scroll: drawn)
        XCTAssertEqual(shown.rows(hasPicture: true, read: read), ["line 558"])
        XCTAssertEqual(reads, 1)
    }

    /// A frame already on screen as the watch began is read before any frame is published.
    func testAFrameOnScreenBeforeTheWatchIsRead() {
        var shown = GhosttyPublishedFrameRows<[String]>()
        XCTAssertEqual(shown.rows(hasPicture: true) { _ in ["line 1"] }, ["line 1"])
    }
}
