import CoreGraphics
import Foundation
import IOSurface
import QuartzCore

/// Swift-owned pixels copied from one frame already published by Ghostty's
/// IOSurface renderer layer. Reading never asks the renderer to draw.
struct GhosttyIOSurfaceFrame: Sendable {
    enum ReadError: Error {
        case lockFailed
        case invalidGeometry
        case unsupportedPixelFormat(UInt32)
        case imageCreationFailed
    }

    private static let bgraPixelFormat: UInt32 = 0x4247_5241

    let width: Int
    let height: Int
    let bytesPerRow: Int
    let bytes: Data
    /// The colour space the renderer tagged its surface with (`kIOSurfaceColorSpace`), by name: Ghostty draws in
    /// Display P3, and a picture read as sRGB showed its colours shifted while a frame was held (2026-12-15).
    var colorSpaceName: String?

    static func rendererLayer(in viewLayer: CALayer) -> CALayer? {
        let layers = viewLayer.sublayers ?? []
        if let published = layers.first(where: { iosurface(from: $0) != nil }) {
            return published
        }
        // Ghostty's iOS Metal renderer installs exactly one direct sublayer.
        // Before its first frame that layer has no contents yet.
        return layers.count == 1 ? layers[0] : nil
    }

    static func dimensions(in layer: CALayer) -> (width: Int, height: Int)? {
        guard let surface = iosurface(from: layer) else { return nil }
        return (IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface))
    }

    /// Copies the currently published IOSurface while the caller still owns
    /// the layer publication boundary. Retaining the IOSurface is not enough:
    /// Metal reuses its fixed frame targets, so later draws may overwrite the
    /// same allocation even while another owner holds a CF reference.
    static func read(from layer: CALayer) throws -> Self {
        try tagged(copyPixels(from: layer, sourceRect: nil), from: layer)
    }

    static func read(from layer: CALayer, sourceRect: CGRect) throws -> Self {
        try tagged(copyPixels(from: layer, sourceRect: sourceRect), from: layer)
    }

    /// `frame` with the colour space of the surface `layer` shows.
    private static func tagged(_ frame: Self, from layer: CALayer) -> Self {
        var frame = frame
        frame.colorSpaceName = iosurface(from: layer).flatMap(colorSpaceName(of:))
        return frame
    }

    private static func copyPixels(
        from layer: CALayer,
        sourceRect: CGRect?
    ) throws -> Self {
        guard let surface = iosurface(from: layer) else {
            throw ReadError.invalidGeometry
        }
        guard IOSurfaceLock(surface, .readOnly, nil) == 0 else {
            throw ReadError.lockFailed
        }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }

        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        guard width > 0, height > 0, bytesPerRow >= width * 4 else {
            throw ReadError.invalidGeometry
        }
        let optionalBase: UnsafeMutableRawPointer? = IOSurfaceGetBaseAddress(surface)
        guard let base = optionalBase else {
            throw ReadError.invalidGeometry
        }
        let pixelFormat = IOSurfaceGetPixelFormat(surface)
        guard pixelFormat == bgraPixelFormat else {
            throw ReadError.unsupportedPixelFormat(pixelFormat)
        }
        guard let sourceRect else {
            let (byteCount, overflow) = bytesPerRow.multipliedReportingOverflow(
                by: height
            )
            guard !overflow else { throw ReadError.invalidGeometry }
            return Self(
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                bytes: Data(bytes: base, count: byteCount)
            )
        }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let copiedRect = sourceRect.standardized.integral.intersection(bounds)
        guard !copiedRect.isNull, !copiedRect.isEmpty else {
            throw ReadError.invalidGeometry
        }
        let copiedX = Int(copiedRect.minX)
        let copiedY = Int(copiedRect.minY)
        let copiedWidth = Int(copiedRect.width)
        let copiedHeight = Int(copiedRect.height)
        let copiedBytesPerRow = copiedWidth * 4
        let (byteCount, overflow) = copiedBytesPerRow.multipliedReportingOverflow(
            by: copiedHeight
        )
        guard !overflow else { throw ReadError.invalidGeometry }
        var bytes = Data(count: byteCount)
        bytes.withUnsafeMutableBytes { destination in
            guard let destinationBase = destination.baseAddress else { return }
            for row in 0..<copiedHeight {
                let source = base.advanced(
                    by: (copiedY + row) * bytesPerRow + copiedX * 4
                )
                destinationBase.advanced(by: row * copiedBytesPerRow).copyMemory(
                    from: source,
                    byteCount: copiedBytesPerRow
                )
            }
        }
        return Self(
            width: copiedWidth,
            height: copiedHeight,
            bytesPerRow: copiedBytesPerRow,
            bytes: bytes
        )
    }

    /// Whether the frame has pixels. A hidden surface's released swap chain reads as zeros, alpha
    /// and all, where any frame Ghostty drew is opaque: its corners and centre are sampled.
    var hasPixels: Bool {
        guard width > 0, height > 0 else { return false }
        let points = [(0, 0), (width - 1, 0), (width / 2, height / 2), (0, height - 1), (width - 1, height - 1)]
        return points.contains { column, row in
            let alpha = row * bytesPerRow + column * 4 + 3
            return alpha < bytes.count && bytes[bytes.startIndex + alpha] != 0
        }
    }

    func image() throws -> CGImage {
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpaceName.flatMap { CGColorSpace(name: $0 as CFString) } ?? Self.colorSpace,
                bitmapInfo: Self.bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              )
        else { throw ReadError.imageCreationFailed }
        return image
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        ?? CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)
    )

    /// The name of the colour space `surface` is tagged with, if it has one CoreGraphics names.
    private static func colorSpaceName(of surface: IOSurface) -> String? {
        guard let list = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace) else { return nil }
        return CGColorSpace(propertyListPlist: list).flatMap { $0.name as String? }
    }

    private static func iosurface(from layer: CALayer) -> IOSurface? {
        guard let contents = layer.contents else { return nil }
        let value = contents as CFTypeRef
        guard CFGetTypeID(value) == IOSurfaceGetTypeID() else { return nil }
        return unsafeDowncast(contents as AnyObject, to: IOSurface.self)
    }
}
