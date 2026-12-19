import XCTest
@testable import VoiceMux

final class TmuxDebugLogBufferTests: XCTestCase {
    func testBatchJoinsLinesWithNewlines() {
        var buffer = TmuxDebugLogBuffer()
        buffer.add("one")
        buffer.add("two")

        XCTAssertEqual(buffer.takeBatch(), "one\ntwo\n")
        XCTAssertNil(buffer.takeBatch())
    }

    func testEmptyBufferHasNoBatch() {
        var buffer = TmuxDebugLogBuffer()

        XCTAssertNil(buffer.takeBatch())
    }

    func testCapDropsOldestAndAddsOneDropLine() {
        var buffer = TmuxDebugLogBuffer(maxLines: 2_000)
        for index in 0...2_000 {
            buffer.add("line \(index)")
        }

        let lines = buffer.takeBatch()?.split(separator: "\n").map(String.init) ?? []
        XCTAssertEqual(lines.first, "debugStream.dropped count=1")
        XCTAssertEqual(lines.dropFirst().first, "line 1")
        XCTAssertEqual(lines.last, "line 2000")
        XCTAssertEqual(lines.count, 2_001)
    }

    func testByteCapDropsOldest() {
        var buffer = TmuxDebugLogBuffer(maxLines: 100, maxBytes: 10)
        buffer.add("aaaa")
        buffer.add("bbbb")
        buffer.add("cccc")

        XCTAssertEqual(buffer.takeBatch(), "debugStream.dropped count=1\nbbbb\ncccc\n")
    }

    func testPutBackGoesFirst() {
        var buffer = TmuxDebugLogBuffer()
        buffer.add("one")
        let batch = buffer.takeBatch()
        buffer.add("two")

        buffer.putBack(batch ?? "")

        XCTAssertEqual(buffer.takeBatch(), "one\ntwo\n")
    }

    func testPutBackKeepsOneDropCount() {
        var buffer = TmuxDebugLogBuffer(maxLines: 2)
        buffer.add("one")
        buffer.add("two")
        buffer.add("three")
        let batch = buffer.takeBatch()
        buffer.putBack(batch ?? "")
        buffer.add("four")

        XCTAssertEqual(buffer.takeBatch(), "debugStream.dropped count=2\nthree\nfour\n")
    }

    func testRemoveAllEmpties() {
        var buffer = TmuxDebugLogBuffer(maxLines: 1)
        buffer.add("one")
        buffer.add("two")

        buffer.removeAll()

        XCTAssertNil(buffer.takeBatch())
        buffer.add("three")
        XCTAssertEqual(buffer.takeBatch(), "three\n")
    }
}
