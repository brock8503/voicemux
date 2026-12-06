import CoreGraphics
import ImageIO
import XCTest
@testable import VoiceMux

final class GhosttyVideoPosterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("GhosttyVideoPosterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        try super.tearDownWithError()
    }

    func testAPosterIsAStillFromTheVideoWithItsLength() async throws {
        let movie = directory.appendingPathComponent("clip.mov")
        try await GhosttyDebugTestMovie.write(to: movie, duration: 13)

        let poster = try await GhosttyVideoPosterGenerator.poster(for: movie)

        let image = try XCTUnwrap(decoded(poster.imageData))
        XCTAssertLessThanOrEqual(max(image.width, image.height), GhosttyVideoPosterGenerator.maxPixelDimension)
        XCTAssertGreaterThan(image.width, image.height, "A wide video gives a wide still.")
        XCTAssertTrue(isOrange(pixel(in: image, x: 0.5, y: 0.25)), "The still is the video's picture, upright.")
        XCTAssertTrue(isBlue(pixel(in: image, x: 0.5, y: 0.75)))
        XCTAssertEqual(try XCTUnwrap(poster.duration), 13, accuracy: 0.05)
        XCTAssertEqual(poster.durationText, "0:13")
    }

    /// A phone held upright records a wide picture and a turn; the still is turned as the video plays.
    func testAPosterIsTurnedAsTheVideoPlays() async throws {
        let movie = directory.appendingPathComponent("upright.mov")
        try await GhosttyDebugTestMovie.write(to: movie, duration: 2, transform: CGAffineTransform(rotationAngle: .pi / 2))

        let poster = try await GhosttyVideoPosterGenerator.poster(for: movie)

        let image = try XCTUnwrap(decoded(poster.imageData))
        XCTAssertGreaterThan(image.height, image.width)
        XCTAssertLessThanOrEqual(image.height, GhosttyVideoPosterGenerator.maxPixelDimension)
    }

    func testAFileThatIsNotAVideoHasNoPoster() async throws {
        let notAMovie = directory.appendingPathComponent("broken.mov")
        try Data((0..<4096).map { UInt8($0 % 251) }).write(to: notAMovie)

        let poster = await GhosttyVideoPosterGenerator.posterIfPossible(for: notAMovie)

        XCTAssertNil(poster)
    }

    func testTheLengthReadsAsAClock() {
        XCTAssertEqual(GhosttyVideoPoster.durationText(0), "0:00")
        XCTAssertEqual(GhosttyVideoPoster.durationText(12.6), "0:13")
        XCTAssertEqual(GhosttyVideoPoster.durationText(724), "12:04")
        XCTAssertEqual(GhosttyVideoPoster.durationText(3_729), "1:02:09")
        XCTAssertNil(GhosttyVideoPoster.durationText(.nan))
        XCTAssertNil(GhosttyVideoPoster.durationText(-1))
        XCTAssertNil(GhosttyVideoPoster(imageData: Data(), duration: nil).durationText)
    }

    private func decoded(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// The pixel at a fraction across and down from the top left, as red, green and blue from 0 to 255.
    private func pixel(in image: CGImage, x: CGFloat, y: CGFloat) -> (red: Int, green: Int, blue: Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &bytes,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        let px = CGFloat(image.width) * x
        let py = CGFloat(image.height) * (1 - y)
        context?.draw(image, in: CGRect(x: -px, y: -py, width: CGFloat(image.width), height: CGFloat(image.height)))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func isOrange(_ pixel: (red: Int, green: Int, blue: Int)) -> Bool {
        pixel.red > 200 && pixel.blue < 100
    }

    private func isBlue(_ pixel: (red: Int, green: Int, blue: Int)) -> Bool {
        pixel.blue > 170 && pixel.red < 100
    }
}
