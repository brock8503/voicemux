import ImageIO
import XCTest
@testable import VoiceMux

final class GhosttyTerminalImageTests: XCTestCase {
    func testRejectsPixelsThatDoNotFillTheImage() {
        XCTAssertNil(GhosttyTerminalImage(width: 2, height: 2, rgba: Data(count: 15)))
        XCTAssertNil(GhosttyTerminalImage(width: 0, height: 2, rgba: Data()))
    }

    /// Kitty sends straight alpha; the PNG keeps the colour of a half transparent pixel.
    func testPNGRoundTripsTheRGBAPixels() throws {
        let rgba = Data([
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 200, 100, 50, 128,
        ])
        let image = try XCTUnwrap(GhosttyTerminalImage(width: 2, height: 2, rgba: rgba))
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 2)

        let png = try XCTUnwrap(image.pngData())
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 2)
        XCTAssertEqual(decoded.height, 2)

        var pixels = [UInt8](repeating: 0, count: 16)
        let context = try XCTUnwrap(CGContext(
            data: &pixels,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: 2, height: 2))

        XCTAssertEqual(Array(pixels[0..<12]), Array(rgba[0..<12]))
        // Read back premultiplied: straight (200, 100, 50, 128) is about (100, 50, 25, 128).
        XCTAssertEqual(pixels[15], 128)
        XCTAssertEqual(Int(pixels[12]), 100, accuracy: 1)
        XCTAssertEqual(Int(pixels[13]), 50, accuracy: 1)
        XCTAssertEqual(Int(pixels[14]), 25, accuracy: 1)
    }
}
