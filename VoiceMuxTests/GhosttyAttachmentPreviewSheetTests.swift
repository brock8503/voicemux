import UIKit
import XCTest

@testable import VoiceMux

@MainActor
final class GhosttyAttachmentPreviewSheetTests: XCTestCase {
    func testTheSubtitleSaysWhereItIsAndItsSize() {
        XCTAssertEqual(
            GhosttyAttachmentPreviewSheet.subtitle(position: 2, count: 3, byteCount: nil),
            "Attachment 2 of 3"
        )
        let sized = GhosttyAttachmentPreviewSheet.subtitle(position: 1, count: 1, byteCount: 1_200_000)
        XCTAssertTrue(sized.hasPrefix("Attachment 1 of 1 \u{00B7} "), sized)
        XCTAssertTrue(sized.hasSuffix("MB"), sized)
    }

    func testAPicturesSizeIsItsBytesAndTextHasNone() {
        let picture = GhosttyPendingAttachment(kind: .picture, title: "p", previewPayload: .imageData(Data(count: 2_048)))
        XCTAssertEqual(GhosttyAttachmentPreviewSheet.byteCount(of: picture), 2_048)
        let text = GhosttyPendingAttachment(kind: .pasteboardText, title: "t", payload: .text("hello"))
        XCTAssertNil(GhosttyAttachmentPreviewSheet.byteCount(of: text))
    }

    /// A picture goes as a picture, so the share sheet offers Save Image; a link as itself, text as text.
    func testShareHandsOnEachKindAsItself() throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { _ in }
        let picture = GhosttyPendingAttachment(kind: .picture, title: "p", previewPayload: .imageData(png))
        XCTAssertTrue(GhosttyAttachmentPreviewSheet.shareItems(for: picture).first is UIImage)
        let url = try XCTUnwrap(URL(string: "https://example.com/a"))
        let link = GhosttyPendingAttachment(kind: .pasteboardLink, title: "l", payload: .link(url))
        XCTAssertEqual(GhosttyAttachmentPreviewSheet.shareItems(for: link).first as? URL, url)
        let text = GhosttyPendingAttachment(kind: .pasteboardText, title: "t", payload: .text("hello"))
        XCTAssertEqual(GhosttyAttachmentPreviewSheet.shareItems(for: text).first as? String, "hello")
        let broken = GhosttyPendingAttachment(kind: .picture, title: "b", previewPayload: .imageData(Data([1, 2])))
        XCTAssertTrue(GhosttyAttachmentPreviewSheet.shareItems(for: broken).isEmpty)
    }

    /// The header offers Share for exactly what has something to hand on, without decoding a picture to find out.
    func testShareIsOfferedForWhatCanBeHandedOn() throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { _ in }
        let url = try XCTUnwrap(URL(string: "https://example.com/a"))
        let attachments = [
            GhosttyPendingAttachment(kind: .picture, title: "p", previewPayload: .imageData(png)),
            GhosttyPendingAttachment(kind: .picture, title: "b", previewPayload: .imageData(Data([1, 2]))),
            GhosttyPendingAttachment(kind: .picture, title: "e", previewPayload: .imageData(Data())),
            GhosttyPendingAttachment(kind: .pasteboardLink, title: "l", payload: .link(url)),
            GhosttyPendingAttachment(kind: .pasteboardText, title: "t", payload: .text("hello")),
        ]
        for attachment in attachments {
            XCTAssertEqual(
                GhosttyAttachmentPreviewSheet.canShare(attachment),
                !GhosttyAttachmentPreviewSheet.shareItems(for: attachment).isEmpty,
                attachment.title
            )
        }
    }
}
