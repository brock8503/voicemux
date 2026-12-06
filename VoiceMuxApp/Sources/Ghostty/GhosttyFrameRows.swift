import CoreGraphics
import Foundation

/// Where a published frame's cursor is and how far down its content reaches, as the fork attaches them to the
/// renderer's layer with each frame (`remux/frame_rows.zig`): the picture actually on screen, not the terminal's
/// newer state. In surface pixels from the surface's top edge, padding included, until `points(scale:)`.
struct GhosttyFrameRows: Equatable, Sendable {
    enum DecodeError: Error, Equatable {
        case shortBuffer(length: Int)
        case unsupportedVersion(UInt32)
    }

    /// The layer key holding the frame's rows as `NSData`.
    static let layerKey = "remuxFrameRows"

    /// The cursor's row, nil when the terminal shows no cursor. A row scrolled partly off the top starts above 0.
    var cursorTop: CGFloat?
    var cursorBottom: CGFloat?
    /// The bottom of the lowest row with anything drawn, nil when nothing is.
    var contentBottom: CGFloat?
    /// The scroll state the frame was drawn at (version 2 and later), nil from an older kit.
    var scroll: GhosttySurfaceScrollState?

    init(cursorTop: CGFloat?, cursorBottom: CGFloat?, contentBottom: CGFloat?) {
        self.cursorTop = cursorTop
        self.cursorBottom = cursorBottom
        self.contentBottom = contentBottom
    }

    /// Decodes the 16 bytes the fork publishes, read by offset: `cursor_top`, `cursor_bottom` and `content_bottom`
    /// as little-endian `f32`s at 0, 4 and 8, and the layout's version as a `u32` at 12. -1 means none; a cursor is
    /// there when its bottom is below its top.
    init(_ data: Data) throws {
        guard data.count >= Self.byteCount else { throw DecodeError.shortBuffer(length: data.count) }
        let bytes = [UInt8](data.prefix(Self.byteCount))
        func word(at offset: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        let version = word(at: 12)
        guard version >= 1 else { throw DecodeError.unsupportedVersion(version) }
        func value(at offset: Int) -> CGFloat? {
            let value = Float(bitPattern: word(at: offset))
            return value.isFinite ? CGFloat(value) : nil
        }
        let top = value(at: 0)
        let bottom = value(at: 4)
        let hasCursor = top.flatMap { top in bottom.map { $0 > top } } ?? false
        let content = value(at: 8)
        self.init(
            cursorTop: hasCursor ? top : nil,
            cursorBottom: hasCursor ? bottom : nil,
            contentBottom: content.flatMap { $0 > 0 ? $0 : nil }
        )
        // Version 2 adds the scroll state at 16: total, offset and len as little-endian `u64`s, then the part of a
        // row as an `f32` at 40.
        guard version >= 2, data.count >= Self.scrolledByteCount else { return }
        let scrolled = [UInt8](data.prefix(Self.scrolledByteCount))
        func long(at offset: Int) -> UInt64 {
            scrolled.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
        }
        let part = scrolled.withUnsafeBytes {
            Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self)))
        }
        scroll = GhosttySurfaceScrollState(
            total: long(at: 16), offset: long(at: 24), len: long(at: 32),
            cellOffset: part.isFinite ? Double(part) : 0
        )
    }

    /// The same rows in points, for a surface drawn at `scale` pixels a point.
    func points(scale: CGFloat) -> GhosttyFrameRows {
        guard scale.isFinite, scale > 0 else { return self }
        var rows = GhosttyFrameRows(
            cursorTop: cursorTop.map { $0 / scale },
            cursorBottom: cursorBottom.map { $0 / scale },
            contentBottom: contentBottom.map { $0 / scale }
        )
        rows.scroll = scroll
        return rows
    }

    private static let byteCount = 16
    private static let scrolledByteCount = 48
}
