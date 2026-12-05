import UIKit
import XCTest
@testable import VoiceMux

@MainActor
final class GhosttyTerminalImagePreviewTests: XCTestCase {
    private func makeImage() throws -> GhosttyTerminalImage {
        try XCTUnwrap(GhosttyTerminalImage(width: 1, height: 1, rgba: Data([10, 20, 30, 255])))
    }

    func testATappedImageOpensThePreviewAndCloseDismissesIt() throws {
        let image = try makeImage()
        var presentation = GhosttyTerminalImagePreviewPresentation()
        XCTAssertNil(presentation.image)

        presentation.open(surfaceID: UUID(), image: image)
        XCTAssertEqual(presentation.image, image)

        presentation.close()
        XCTAssertNil(presentation.image)
    }

    func testSharesTheImageAsAPictureSoSaveImageIsOffered() throws {
        let items = GhosttyTerminalImagePreview.shareItems(for: try makeImage())
        XCTAssertEqual(items.count, 1)
        let shared = try XCTUnwrap(items.first as? UIImage)
        XCTAssertEqual(shared.size, CGSize(width: 1, height: 1))
    }

    func testTheSubtitleIsThePicturesSize() throws {
        XCTAssertEqual(GhosttyTerminalImagePreview.subtitle(for: try makeImage()), "1 \u{00D7} 1")
    }

    func testTheSubtitleSaysWhereThePictureWasPrinted() throws {
        let location = TerminalLocationTitle(session: "init", window: "voicemux", pane: "bash")
        XCTAssertEqual(
            GhosttyTerminalImagePreview.subtitle(for: try makeImage(), location: location),
            "1 \u{00D7} 1 \u{00B7} init \u{203A} voicemux \u{203A} bash"
        )
        let sessionOnly = TerminalLocationTitle(session: "init", window: nil, pane: nil)
        XCTAssertEqual(
            GhosttyTerminalImagePreview.subtitle(for: try makeImage(), location: sessionOnly),
            "1 \u{00D7} 1 \u{00B7} init"
        )
    }

    func testTheAppCanAskToSaveImagesToThePhotoLibrary() {
        let usage = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String
        XCTAssertEqual(usage, "VoiceMux saves images from the terminal to your photo library.")
    }
}
