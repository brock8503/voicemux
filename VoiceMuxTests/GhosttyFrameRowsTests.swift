import XCTest

@testable import VoiceMux

final class GhosttyFrameRowsTests: XCTestCase {
    /// The fork's `FrameRows` as the layer carries it: three little-endian `f32`s (cursor top, cursor bottom,
    /// content bottom, surface pixels from the surface's top edge) and a `u32` version, 16 bytes.
    private func buffer(_ cursorTop: Float, _ cursorBottom: Float, _ contentBottom: Float, version: UInt32 = 1) -> Data {
        var data = Data()
        for value in [cursorTop, cursorBottom, contentBottom] {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        withUnsafeBytes(of: version.littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    func testAFrameDecodesByOffset() throws {
        let data = buffer(22, 42, 62)
        XCTAssertEqual(data.count, 16)
        let rows = try GhosttyFrameRows(data)
        XCTAssertEqual(rows.cursorTop, 22)
        XCTAssertEqual(rows.cursorBottom, 42)
        XCTAssertEqual(rows.contentBottom, 62)
    }

    /// -1 means none: no cursor shown, or nothing drawn.
    func testNoCursorAndNothingDrawnAreNil() throws {
        let rows = try GhosttyFrameRows(buffer(-1, -1, -1))
        XCTAssertNil(rows.cursorTop)
        XCTAssertNil(rows.cursorBottom)
        XCTAssertNil(rows.contentBottom)
    }

    /// A row scrolled partly off the top starts above 0; its cursor is still there, since its bottom is below its top.
    func testACursorPartlyAboveTheTopIsStillACursor() throws {
        let rows = try GhosttyFrameRows(buffer(-3, 17, 97))
        XCTAssertEqual(rows.cursorTop, -3)
        XCTAssertEqual(rows.cursorBottom, 17)
    }

    /// Version 2 (48 bytes) adds the scroll state the frame was drawn at: total, offset and len as `u64`s at 16, 24
    /// and 32, the part of a row as an `f32` at 40. The bytes are the fork's own vector (`remux/frame_rows.zig`, "the
    /// scroll state goes with the rows, byte for byte as the embedder reads them").
    func testAVersionTwoFrameCarriesTheScrollStateItWasDrawnAt() throws {
        let hex = "0000b041000028420000784202000000bc02000000000000690200000000000053000000000000000000803e00000000"
        let data = Data(stride(from: 0, to: hex.count, by: 2).map { at in
            let start = hex.index(hex.startIndex, offsetBy: at)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        })
        XCTAssertEqual(data.count, 48)
        let rows = try GhosttyFrameRows(data)
        XCTAssertEqual(rows.cursorTop, 22)
        XCTAssertEqual(rows.cursorBottom, 42)
        XCTAssertEqual(rows.contentBottom, 62)
        XCTAssertEqual(rows.scroll, GhosttySurfaceScrollState(total: 700, offset: 617, len: 83, cellOffset: 0.25))
        XCTAssertEqual(rows.points(scale: 2).scroll, rows.scroll)
    }

    /// A version 1 frame has no scroll state, and a later version's first 16 bytes read as version 1's.
    func testAVersionOneFrameHasNoScrollStateAndALaterOneStillDecodes() throws {
        XCTAssertNil(try GhosttyFrameRows(buffer(22, 42, 62)).scroll)
        let later = try GhosttyFrameRows(buffer(22, 42, 62, version: 3))
        XCTAssertEqual(later.cursorBottom, 42)
        XCTAssertNil(later.scroll, "too short for the scroll state")
    }

    func testVersionZeroDoesNotDecode() {
        // 0 is a value that never described a frame.
        XCTAssertThrowsError(try GhosttyFrameRows(buffer(22, 42, 62, version: 0))) { error in
            XCTAssertEqual(error as? GhosttyFrameRows.DecodeError, .unsupportedVersion(0))
        }
    }

    func testAShortBufferDoesNotDecode() {
        XCTAssertThrowsError(try GhosttyFrameRows(buffer(22, 42, 62).prefix(12))) { error in
            XCTAssertEqual(error as? GhosttyFrameRows.DecodeError, .shortBuffer(length: 12))
        }
        XCTAssertThrowsError(try GhosttyFrameRows(Data())) { error in
            XCTAssertEqual(error as? GhosttyFrameRows.DecodeError, .shortBuffer(length: 0))
        }
    }

    /// A slice that doesn't start at index 0 decodes the same.
    func testASliceDecodes() throws {
        let data = (Data([0xFF]) + buffer(22, 42, 62)).dropFirst()
        XCTAssertEqual(try GhosttyFrameRows(data).contentBottom, 62)
    }

    func testPointsDivideByTheScale() throws {
        let rows = try GhosttyFrameRows(buffer(60, 120, 180)).points(scale: 3)
        XCTAssertEqual(rows.cursorTop, 20)
        XCTAssertEqual(rows.cursorBottom, 40)
        XCTAssertEqual(rows.contentBottom, 60)
        let none = try GhosttyFrameRows(buffer(-1, -1, -1)).points(scale: 3)
        XCTAssertNil(none.cursorBottom)
        XCTAssertNil(none.contentBottom)
    }
}
