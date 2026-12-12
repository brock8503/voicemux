import CoreGraphics
import UIKit
import XCTest
@testable import VoiceMux

/// A resize's held picture, drawn in the held view's picture layer at its own size: it fades out where it is when the
/// hold lets go, and the held view's own image never draws it a second time under the layer.
final class GhosttyHeldPictureReleaseTests: XCTestCase {
    private static func picture(width: Int = 4, height: Int = 8) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        return try XCTUnwrap(context.makeImage())
    }

    /// A container whose held view shows `picture` placed in its layer over the window, as a rotation's hold leaves it.
    @MainActor
    private func containerShowingResizedPicture(_ picture: CGImage) -> GhosttyPaneScrollContainerView {
        let container = GhosttyPaneScrollContainerView(frame: CGRect(x: 0, y: 0, width: 440, height: 800))
        container.redrawSettlePictureLayer.contents = picture
        container.redrawSettlePictureLayer.frame = CGRect(x: 0, y: -300, width: 440, height: 1100)
        container.redrawSettleImageView.image = nil
        container.redrawSettleImageView.backgroundColor = .black
        container.redrawSettleImageView.frame = CGRect(x: 0, y: 0, width: 440, height: 800)
        return container
    }

    /// The hold let go and its picture is fading out: a layout pinning the surface meanwhile leaves the picture, its
    /// place and its background as they were, rather than emptying the layer and cutting the fade short.
    @MainActor
    func testAReleasedHoldsPictureStaysPlacedThroughItsFade() throws {
        let container = containerShowingResizedPicture(try Self.picture())
        let placed = container.redrawSettleImageView.frame

        container.placeHeldPictureAtSurface(frame: nil, held: CGRect(x: 0, y: -700, width: 440, height: 1500))

        XCTAssertNotNil(container.redrawSettlePictureLayer.contents, "the fading picture was emptied")
        XCTAssertEqual(container.redrawSettleImageView.frame, placed)
        XCTAssertEqual(container.redrawSettlePictureLayer.frame, CGRect(x: 0, y: -300, width: 440, height: 1100))
        XCTAssertEqual(container.redrawSettleImageView.backgroundColor, .black)
    }

    /// A new hold over a picture of the surface's own size: the layer empties and the held view shows that frame at
    /// the surface's place.
    @MainActor
    func testASameSizeHoldTakesTheHeldViewBackToTheSurface() throws {
        let container = containerShowingResizedPicture(try Self.picture())
        let held = CGRect(x: 0, y: -700, width: 440, height: 1500)

        container.placeHeldPictureAtSurface(frame: try Self.picture(width: 2, height: 2), held: held)

        XCTAssertNil(container.redrawSettlePictureLayer.contents)
        XCTAssertNotNil(container.redrawSettleImageView.image)
        XCTAssertEqual(container.redrawSettleImageView.frame, held)
    }

    /// With no layer picture and no frame, the held view still follows the surface's place.
    @MainActor
    func testWithNoPictureTheHeldViewFollowsTheSurface() {
        let container = GhosttyPaneScrollContainerView(frame: CGRect(x: 0, y: 0, width: 440, height: 800))
        let held = CGRect(x: 0, y: -40, width: 440, height: 900)

        container.placeHeldPictureAtSurface(frame: nil, held: held)

        XCTAssertEqual(container.redrawSettleImageView.frame, held)
    }

    /// The layer already draws the held frame: the held view's own image must not draw it again under the layer.
    @MainActor
    func testTheLayerShowingTheFrameIsKnown() throws {
        let picture = try Self.picture()
        let container = containerShowingResizedPicture(picture)

        XCTAssertTrue(container.heldPictureLayerShows(picture))
        XCTAssertFalse(container.heldPictureLayerShows(try Self.picture(width: 2, height: 2)))
        container.redrawSettlePictureLayer.contents = nil
        XCTAssertFalse(container.heldPictureLayerShows(picture))
    }
}
