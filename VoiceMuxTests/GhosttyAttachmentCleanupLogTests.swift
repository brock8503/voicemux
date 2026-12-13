import XCTest
@testable import VoiceMux

/// A failed upload whose temporary file can't be removed either logs that, but not the remote path: it holds the
/// user's file name, and with an absolute remote root their home folder.
@MainActor
final class GhosttyAttachmentCleanupLogTests: XCTestCase {
    func testAFailedCleanupLogsNoPath() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store
        store.clear()

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let localURL = folder.appendingPathComponent("Tax return.pdf")
        try Data("hello".utf8).write(to: localURL)
        let job = GhosttyAttachmentTransferJob(
            workspaceID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            transferID: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
            sources: [
                GhosttyAttachmentTransferSource(title: "Tax", payload: .file(localURL, filename: "Tax return.pdf"))
            ]
        )
        let client = FakeGhosttyAttachmentSFTPClient(failure: .uploadAndRemove)
        let service = GhosttyAttachmentSFTPTransferService(client: client)
        _ = try? await service.transfer(job, progress: { _ in })

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init).filter { $0.contains("attachment.tempCleanupFailed") }
        XCTAssertEqual(lines.count, 1, "\(lines)")
        XCTAssertFalse(lines.joined().contains("Tax"), "\(lines)")
        XCTAssertFalse(lines.joined().contains(".cache"), "\(lines)")
    }
}
