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

    // MARK: Room

    /// With the keyboard down the drawer at half height has room, and a tall picture shows whole, as before.
    func testADrawerWithRoomShowsTheWholePicture() {
        let layout = GhosttyTerminalImagePreviewLayout(
            area: CGSize(width: 402, height: 430), picture: CGSize(width: 2412, height: 2622)
        )
        XCTAssertFalse(layout.isSquished)
        XCTAssertEqual(layout.fit, .whole)
        let tall = GhosttyTerminalImagePreviewLayout(area: CGSize(width: 402, height: 430), picture: CGSize(width: 400, height: 1600))
        XCTAssertFalse(tall.isSquished)
        XCTAssertEqual(tall.fit, .whole)
    }

    /// Squeezed above the keyboard, a picture taller than the room fits by width, to scroll down.
    func testASquishedDrawerFitsATallPictureByWidth() {
        let layout = GhosttyTerminalImagePreviewLayout(
            area: CGSize(width: 402, height: 170), picture: CGSize(width: 2412, height: 2622)
        )
        XCTAssertTrue(layout.isSquished)
        XCTAssertEqual(layout.fit, .width)
    }

    /// A wide picture that fits whole at the room's width stays whole.
    func testASquishedDrawerKeepsAPictureThatFitsByWidthWhole() {
        let layout = GhosttyTerminalImagePreviewLayout(
            area: CGSize(width: 402, height: 200), picture: CGSize(width: 1600, height: 400)
        )
        XCTAssertTrue(layout.isSquished)
        XCTAssertEqual(layout.fit, .whole)
    }

    /// The edge: a drawer less tall than 60% of its width is squished.
    func testTheDrawerIsSquishedBelowSixtyPercentOfItsWidth() {
        let picture = CGSize(width: 100, height: 100)
        XCTAssertTrue(GhosttyTerminalImagePreviewLayout(area: CGSize(width: 400, height: 239), picture: picture).isSquished)
        XCTAssertFalse(GhosttyTerminalImagePreviewLayout(area: CGSize(width: 400, height: 240), picture: picture).isSquished)
        XCTAssertFalse(GhosttyTerminalImagePreviewLayout(area: .zero, picture: picture).isSquished)
    }

    /// The zoom view, fitting by width: the picture spans the room from its top, and the bottom fades while there
    /// is more below. Fitting whole, it is centered with no fade.
    func testTheZoomViewFitsATallPictureByWidthFromTheTop() throws {
        let view = GhosttyAttachmentInteractiveImageView(frame: CGRect(x: 0, y: 0, width: 300, height: 150))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 300)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 300))
        }
        view.configure(image: image)
        view.layoutIfNeeded()
        let imageView = try XCTUnwrap(view.subviews.first?.subviews.compactMap { $0 as? UIImageView }.first)
        XCTAssertEqual(imageView.frame.width, 50, accuracy: 0.5, "Whole, it is shrunk to the room's height.")
        XCTAssertFalse(view.isFadingBottom)

        view.fillsWidth = true
        view.layoutIfNeeded()
        XCTAssertEqual(imageView.frame, CGRect(x: 0, y: 0, width: 300, height: 900))
        XCTAssertTrue(view.isFadingBottom)
        XCTAssertTrue(view.isFitted, "It still zooms from here.")
    }

    /// Before iOS 26 the sheet keeps its height under the keyboard, which covers its lower part: that part is not
    /// room. On iOS 26 the sheet stops at the keyboard's top, and no keyboard covers nothing.
    func testTheKeyboardsCoverOfTheDrawerIsNotRoom() {
        let drawer = CGRect(x: 0, y: 426, width: 402, height: 402)
        let keyboard = CGRect(x: 0, y: 583, width: 402, height: 291)
        XCTAssertEqual(GhosttyTerminalImagePreviewLayout.keyboardCover(drawer: drawer, keyboard: keyboard), 245)
        let above = CGRect(x: 0, y: 426, width: 402, height: 157)
        XCTAssertEqual(GhosttyTerminalImagePreviewLayout.keyboardCover(drawer: above, keyboard: keyboard), 0)
        XCTAssertEqual(GhosttyTerminalImagePreviewLayout.keyboardCover(drawer: drawer, keyboard: nil), 0)
        let offScreen = CGRect(x: 0, y: 874, width: 402, height: 291)
        XCTAssertEqual(GhosttyTerminalImagePreviewLayout.keyboardCover(drawer: drawer, keyboard: offScreen), 0)
    }
}
