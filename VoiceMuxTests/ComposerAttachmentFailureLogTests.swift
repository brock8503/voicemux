import XCTest
@testable import VoiceMux

/// A failed attachment send, and a paste the pane refused, leave an error line in the log with the error's kind
/// only: never the file name, which the upload error's remote path holds. A cancelled upload isn't an error.
@MainActor
final class ComposerAttachmentFailureLogTests: XCTestCase {
    private var store: VoiceMuxLogStore { VoiceMuxLogger.shared.store }
    private var wasDetailed = false

    override func setUp() async throws {
        wasDetailed = VoiceMuxLogSettings.shared.isDetailed
        VoiceMuxLogSettings.shared.setDetailed(true)
        store.clear()
    }

    override func tearDown() async throws {
        VoiceMuxLogSettings.shared.setDetailed(wasDetailed)
    }

    private func lines(_ event: String) -> [String] {
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init).filter { $0.contains(event) }
    }

    private func model(_ toasts: VoiceMuxToastQueue = VoiceMuxToastQueue(announce: { _ in })) -> GhosttyComposerModel {
        GhosttyComposerModel(history: nil, toasts: toasts)
    }

    func testAFailedUploadLogsAnErrorWithoutTheFileName() {
        let path = ".cache/voicemux/a/b/.Tax return.pdf.part"
        let failure = GhosttyAttachmentTransferError.uploadFailed(remotePath: path)

        XCTAssertEqual(model().attachmentSendFailed(failure), "Server couldn’t save the attachment.")

        let logged = lines("composer.attachmentSendFailed")
        XCTAssertEqual(logged.count, 1, "\(logged)")
        XCTAssertTrue(logged[0].contains(" error "), logged[0])
        XCTAssertFalse(logged[0].contains("Tax"), logged[0])
    }

    func testACancelledUploadIsNoError() {
        XCTAssertEqual(model().attachmentSendFailed(GhosttyAttachmentTransferError.cancelled), "Upload canceled.")

        XCTAssertTrue(lines("composer.attachmentSendFailed").isEmpty)
        XCTAssertEqual(lines("composer.attachmentSendCancelled").count, 1)
    }

    func testARefusedPasteLogsAnErrorAndSaysTheMessageIsKept() {
        let toasts = VoiceMuxToastQueue(announce: { _ in })

        model(toasts).pasteWasRejected()

        XCTAssertEqual(toasts.current?.message, "Couldn’t send. Message kept.")
        XCTAssertEqual(lines("composer.pasteRejected").count, 1)
    }
}
