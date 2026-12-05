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

    func testAnotherVersionDoesNotDecode() {
        XCTAssertThrowsError(try GhosttyFrameRows(buffer(22, 42, 62, version: 2))) { error in
            XCTAssertEqual(error as? GhosttyFrameRows.DecodeError, .unsupportedVersion(2))
        }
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
