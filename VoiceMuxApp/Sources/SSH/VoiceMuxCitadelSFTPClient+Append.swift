@preconcurrency import Citadel
import Foundation
import NIO

extension VoiceMuxCitadelSFTPClient {
    func appendData(_ data: Data, toFileAtPath path: String) async throws -> Int64 {
        var attributes = SFTPFileAttributes.none
        attributes.permissions = 0o600
        let remoteFile = try await openRemoteFile(at: path, flags: [.write, .append, .create], attributes: attributes)
        do {
            var bytes = ByteBufferAllocator().buffer(capacity: data.count)
            bytes.writeBytes(data)
            let buffer = bytes
            // The server opened the file to append, so every write lands at its end whatever offset it names.
            try await withOperationTimeout {
                try await remoteFile.file.write(buffer)
            }
            let size = try await withOperationTimeout {
                try await remoteFile.file.readAttributes().size
            }
            try await closeRemoteFile(remoteFile)
            return Int64(clamping: size ?? 0)
        } catch let error as VoiceMuxSFTPClientError where error == .operationTimedOut {
            throw error
        } catch {
            try? await closeRemoteFile(remoteFile)
            try await leaseState.checkActive()
            throw error
        }
    }

    func fileSize(atPath path: String) async throws -> Int64? {
        do {
            return Int64(clamping: try await getAttributes(at: path).size ?? 0)
        } catch where isNoSuchFile(error) {
            return nil
        }
    }
}
