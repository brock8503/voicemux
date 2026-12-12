import CoreGraphics
import UIKit
import XCTest

/// What a live terminal screenshot that never settled shows: the last two screenshots and a mask of the pixels that
/// differ between them (white), so a failure says which part of the screen kept changing.
enum LiveTerminalSettleFailure {
    /// The trailing strip, in points, left out of a live terminal's compared pixels: the scroll indicator draws
    /// there after a swipe and fades a few seconds later, and on a slow Mac the settle check's few screenshots
    /// straddled the fade and never matched.
    static let scrollIndicatorWidth: CGFloat = 10

    static func attachments(previous: XCUIScreenshot?, last: XCUIScreenshot, name: String) -> [XCTAttachment] {
        var attachments = [XCTAttachment(screenshot: last)]
        attachments[0].name = name
        if let previous {
            let before = XCTAttachment(screenshot: previous)
            before.name = name + "-previous"
            attachments.append(before)
            if let mask = differenceMask(previous.image, last.image) {
                let difference = XCTAttachment(image: mask)
                difference.name = name + "-difference"
                attachments.append(difference)
            }
        }
        for attachment in attachments { attachment.lifetime = .keepAlways }
        return attachments
    }

    /// White where the two images' pixels differ by more than a few levels, black elsewhere; nil when they can't be
    /// read or aren't the same size.
    static func differenceMask(_ first: UIImage, _ second: UIImage) -> UIImage? {
        guard let one = rgba(first), let two = rgba(second), one.width == two.width, one.height == two.height
        else { return nil }
        var mask = [UInt8](repeating: 0, count: one.width * one.height)
        for index in mask.indices {
            let offset = index * 4
            let delta = (0..<3).reduce(0) { $0 + abs(Int(one.pixels[offset + $1]) - Int(two.pixels[offset + $1])) }
            if delta > 12 { mask[index] = 255 }
        }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let image = CGImage(
                  width: one.width, height: one.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: one.width,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                  decode: nil, shouldInterpolate: false, intent: .defaultIntent
              )
        else { return nil }
        return UIImage(cgImage: image)
    }

    private struct Pixels {
        let pixels: [UInt8]
        let width: Int
        let height: Int
    }

    private static func rgba(_ image: UIImage) -> Pixels? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? Pixels(pixels: pixels, width: width, height: height) : nil
    }
}
