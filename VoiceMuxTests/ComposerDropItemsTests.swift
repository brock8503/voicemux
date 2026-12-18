import UniformTypeIdentifiers
import XCTest
@testable import VoiceMux

/// What a drop on the terminal attaches: files, pictures and videos, the first ten in the order dropped. Text and
/// links are left to the composer's field, which takes them where they land, as a paste.
final class ComposerDropItemsTests: XCTestCase {
    private func provider(_ types: [UTType], named name: String? = nil) -> NSItemProvider {
        let provider = NSItemProvider()
        for type in types {
            provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                completion(Data("x".utf8), nil)
                return nil
            }
        }
        provider.suggestedName = name
        return provider
    }

    func testPicturesVideosAndFilesAreAttachments() {
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.png])))
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.jpeg, .png])))
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.quickTimeMovie])))
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.pdf], named: "Report")))
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.zip], named: "logs")))
    }

    func testTextAndLinksAreNotAttachments() {
        XCTAssertFalse(GhosttyComposerDropItems.isAttachment(provider([.plainText])))
        XCTAssertFalse(GhosttyComposerDropItems.isAttachment(provider([.utf8PlainText, .rtf])))
        XCTAssertFalse(GhosttyComposerDropItems.isAttachment(provider([.url])))
        XCTAssertFalse(GhosttyComposerDropItems.isAttachment(provider([.url, .plainText])))
        XCTAssertFalse(GhosttyComposerDropItems.isAttachment(NSItemProvider()))
    }

    func testATextFileFromFilesIsAnAttachment() {
        // Files names what it drags; a selection of text from Notes has no name.
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.plainText], named: "notes.txt")))
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.json], named: "config.json")))
    }

    func testAPictureWithTextAlongsideIsAnAttachment() {
        XCTAssertTrue(GhosttyComposerDropItems.isAttachment(provider([.png, .plainText])))
    }

    func testTheFileTypeIsTheFirstThatIsNotTextOrALink() {
        XCTAssertEqual(GhosttyComposerDropItems.fileType(of: provider([.plainText, .png])), .png)
        XCTAssertEqual(GhosttyComposerDropItems.fileType(of: provider([.plainText], named: "a.txt")), .plainText)
        XCTAssertNil(GhosttyComposerDropItems.fileType(of: provider([.url])))
    }

    func testTheFirstTenAttachmentsAreTakenInOrder() {
        let pictures = (0..<12).map { provider([.png], named: "p\($0)") }
        let plan = GhosttyComposerDropItems.plan(pictures)
        XCTAssertEqual(plan.attachments.map(\.suggestedName), (0..<10).map { "p\($0)" })
        XCTAssertEqual(plan.leftOut, 2)
    }

    func testTextAmongTheItemsIsLeftOutWithoutCountingAgainstTheLimit() {
        let items = [
            provider([.plainText]), provider([.png], named: "a"), provider([.url]), provider([.pdf], named: "b")
        ]
        let plan = GhosttyComposerDropItems.plan(items)
        XCTAssertEqual(plan.attachments.map(\.suggestedName), ["a", "b"])
        XCTAssertEqual(plan.leftOut, 0)
    }

    func testTheLimitNoticeSaysHowManyWereAdded() {
        XCTAssertNil(GhosttyComposerDropItems.limitNotice(leftOut: 0))
        XCTAssertEqual(GhosttyComposerDropItems.limitNotice(leftOut: 3), "Added the first 10. Drop the rest after.")
    }
}
