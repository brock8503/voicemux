import Foundation
@testable import VoiceMux

/// Attachment sends never append; the debug stream's tests use `InMemoryVoiceMuxSFTPClient`.
extension FakeGhosttyAttachmentSFTPClient {
    func appendData(_ data: Data, toFileAtPath path: String) async throws -> Int64 {
        Int64(data.count)
    }

    func fileSize(atPath path: String) async throws -> Int64? {
        nil
    }
}
