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

    func testASwipeDownFarOrFastEnoughDismisses() {
        XCTAssertFalse(GhosttyTerminalImagePreview.dismissesOnSwipe(translation: 40, predictedEnd: 60))
        XCTAssertTrue(GhosttyTerminalImagePreview.dismissesOnSwipe(translation: 140, predictedEnd: 150))
        XCTAssertTrue(GhosttyTerminalImagePreview.dismissesOnSwipe(translation: 50, predictedEnd: 400))
        XCTAssertFalse(GhosttyTerminalImagePreview.dismissesOnSwipe(translation: -200, predictedEnd: -400))
    }

    func testTheAppCanAskToSaveImagesToThePhotoLibrary() {
        let usage = Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") as? String
        XCTAssertEqual(usage, "VoiceMux saves images from the terminal to your photo library.")
    }
}
