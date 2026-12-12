import CoreGraphics
import UIKit

/// A region of a screenshot as RGBA bytes, to tell drawn content from a flat fill.
struct ScreenshotPixels {
    /// The region as it was cut from the screenshot, for an attachment.
    let image: UIImage
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// `region` of `screenshot`, in the screenshot's points; nil when it falls outside it or can't be read.
    init?(_ screenshot: UIImage, region: CGRect) {
        guard let source = screenshot.cgImage, screenshot.size.width > 0, screenshot.size.height > 0 else {
            return nil
        }
        let scaleX = CGFloat(source.width) / screenshot.size.width
        let scaleY = CGFloat(source.height) / screenshot.size.height
        let crop = CGRect(
            x: region.minX * scaleX, y: region.minY * scaleY,
            width: region.width * scaleX, height: region.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        guard !crop.isNull, crop.width >= 1, crop.height >= 1, let cropped = source.cropping(to: crop) else {
            return nil
        }
        let width = cropped.width, height = cropped.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        self.width = width
        self.height = height
        self.bytes = bytes
        image = UIImage(cgImage: cropped)
    }

    /// The share of the region's pixels, 0 to 1, that differ from its most common colour by more than `tolerance` in
    /// some channel: near 0 for a flat fill, more where text or pictures are drawn on it.
    func contentShare(tolerance: Int = 40) -> Double {
        let count = width * height
        guard count > 0, let reference = background else { return 0 }
        var differing = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            for channel in 0..<3 where abs(Int(bytes[offset + channel]) - reference[channel]) > tolerance {
                differing += 1
                break
            }
        }
        return Double(differing) / Double(count)
    }

    /// The pixel that differs most from the region's most common colour, as red, green and blue from 0 to 255: the
    /// core of a glyph drawn on a flat surface. Nil when nothing differs by more than `tolerance` in some channel.
    func ink(tolerance: Int = 60) -> [Int]? {
        guard let reference = background else { return nil }
        var farthest: [Int]?
        var distance = tolerance
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let pixel = [Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])]
            let difference = (0..<3).map { abs(pixel[$0] - reference[$0]) }.max() ?? 0
            if difference > distance {
                distance = difference
                farthest = pixel
            }
        }
        return farthest
    }

    /// A pixel within `tolerance` of `colour` in every channel, red, green and blue from 0 to 255; nil when none is.
    func ink(near colour: [Int], tolerance: Int = 30) -> [Int]? {
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let pixel = [Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])]
            if (0..<3).allSatisfy({ abs(pixel[$0] - colour[$0]) <= tolerance }) { return pixel }
        }
        return nil
    }

    /// The region's fill: its most common colour, as `background` counts it. A swipe button's colour, under its glyph.
    var mostCommonColor: [Int]? { background }

    /// The most common colour, red, green and blue from 0 to 255, counted in buckets of 8 a channel so one
    /// background's dithering counts as one colour.
    private var background: [Int]? {
        var buckets: [UInt32: Int] = [:]
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let key = UInt32(bytes[offset] >> 3) << 16 | UInt32(bytes[offset + 1] >> 3) << 8 | UInt32(bytes[offset + 2] >> 3)
            buckets[key, default: 0] += 1
        }
        guard let common = buckets.max(by: { $0.value < $1.value })?.key else { return nil }
        return [(common >> 16) & 0x1f, (common >> 8) & 0x1f, common & 0x1f].map { Int($0) * 8 + 4 }
    }
}
