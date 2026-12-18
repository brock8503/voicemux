import UniformTypeIdentifiers
import XCTest
@testable import VoiceMux

/// A drop joins the draft as picking the same files with + and Files does: each under its own name, in the order
/// dropped, a picture shown as one.
@MainActor
final class ComposerDropAttachTests: XCTestCase {
    private func provider(_ type: UTType, named name: String?, data: Data? = Data("x".utf8)) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: type, visibility: .all) { completion in
            if let data {
                completion(data, nil)
            } else {
                completion(nil, CocoaError(.fileReadUnknown))
            }
            return nil
        }
        provider.suggestedName = name
        return provider
    }

    private var png: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    func testADroppedFileIsCopiedUnderItsNameWithItsExtension() async throws {
        let dropped = png
        let url = await GhosttyComposerDropItems.loadFile(provider(.png, named: "Shot", data: dropped))
        let copy = try XCTUnwrap(url)
        XCTAssertEqual(copy.lastPathComponent, "Shot.png")
        XCTAssertEqual(try Data(contentsOf: copy), dropped)
    }

    func testAnItemThatWontLoadIsNotCopied() async {
        let url = await GhosttyComposerDropItems.loadFile(provider(.pdf, named: "Report", data: nil))
        XCTAssertNil(url)
    }

    func testDroppedFilesJoinTheDraftAsFilesPickedWithPlusDo() async {
        let composer = GhosttyComposerModel()
        let missing = await GhosttyComposerDropItems.attach(
            [provider(.png, named: "Shot", data: png), provider(.pdf, named: "Report")],
            to: composer,
            preparing: FailingComposerAttachmentTransferService()
        )
        XCTAssertEqual(missing, 0)
        XCTAssertEqual(composer.attachments.map(\.title), ["Shot.png", "Report.pdf"])
        XCTAssertEqual(composer.attachments.map(\.kind), [.picture, .file])
    }

    func testAFileThatWontLoadIsCountedAndTheRestAreAdded() async {
        let composer = GhosttyComposerModel()
        let missing = await GhosttyComposerDropItems.attach(
            [provider(.pdf, named: "Broken", data: nil), provider(.pdf, named: "Report")],
            to: composer,
            preparing: FailingComposerAttachmentTransferService()
        )
        XCTAssertEqual(missing, 1)
        XCTAssertEqual(composer.attachments.map(\.title), ["Report.pdf"])
    }
}
