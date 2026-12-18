@testable import VoiceMux
import XCTest

/// A send takes away only what it sent. Files picked in Files are added once they are read, which can be after
/// Send was tapped; they stay in the composer for the next message rather than vanish unsent.
@MainActor
final class ComposerSendKeepsNewAttachmentsTests: XCTestCase {
    private final class Pane {
        var pastes: [String] = []
        var paste: CheckedContinuation<Void, Never>?
    }

    private func destination(_ pane: Pane) -> GhosttyComposerSubmissionDestination {
        GhosttyComposerSubmissionDestination(
            workspaceID: UUID(), surfaceID: UUID(), destinationLabel: "main",
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { text in
                pane.pastes.append(text)
                await withCheckedContinuation { pane.paste = $0 }
                return true
            },
            sendEnter: { true }
        )
    }

    func testAFileAddedDuringASendStaysForTheNextMessage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicemux-send-keeps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notes.txt")
        try Data("later".utf8).write(to: url)

        let composer = GhosttyComposerModel(history: ComposerHistoryRecorder())
        let pane = Pane()
        composer.draft = "ls"
        composer.submit(to: destination(pane))
        for _ in 0..<200 where pane.paste == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let paste = try XCTUnwrap(pane.paste, "the paste never started")

        let didAdd = try await composer.addSecurityScopedFiles(
            [url], preparing: FailingComposerAttachmentTransferService()
        )
        XCTAssertTrue(didAdd)
        let added = composer.attachments.map(\.id)
        addTeardownBlock { @MainActor in GhosttyAttachmentStagingStore.cleanup(composer.attachments) }

        paste.resume()
        for _ in 0..<400 where composer.isSubmitting {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(composer.isSubmitting)
        XCTAssertEqual(pane.pastes, ["ls"])
        XCTAssertEqual(composer.draft, "")
        XCTAssertEqual(composer.attachments.map(\.id), added, "the file added during the send was dropped unsent")
    }
}
