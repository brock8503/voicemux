import Foundation
import XCTest

@testable import VoiceMux

/// The filter says how long the longest line it finished in a chunk was, for a slow apply's log: a picture upload's
/// line, held over many chunks, is read whole in the one whose bytes end it.
final class TmuxPassthroughFilterLongestLineTests: XCTestCase {
    func testTheLongestLineFinishedInAChunkIsKept() {
        var filter = TmuxPassthroughFilter()
        _ = filter.filter(Data("%output %0 abc\n%output %0 abcdefgh\n".utf8))
        XCTAssertEqual(filter.longestLineInLastChunk, 20, "\"%output %0 abcdefgh\\n\" is 20 bytes")
    }

    /// A line begun in earlier chunks counts whole in the chunk that ends it, and not in the chunks that only held it.
    func testALineHeldOverChunksCountsWholeWhereItEnds() {
        var filter = TmuxPassthroughFilter()
        let body = String(repeating: "x", count: 5000)
        _ = filter.filter(Data("%output %0 \(body)".utf8))
        XCTAssertEqual(filter.longestLineInLastChunk, 0, "nothing finished yet")
        _ = filter.filter(Data("yz\n".utf8))
        XCTAssertEqual(filter.longestLineInLastChunk, 11 + 5000 + 3)
        _ = filter.filter(Data("%output %0 a\n".utf8))
        XCTAssertEqual(filter.longestLineInLastChunk, 13, "each chunk starts again")
    }
}
