@preconcurrency import Citadel
import Foundation
import NIO

struct VoiceMuxCitadelSFTPClient: VoiceMuxSFTPUploadClient, VoiceMuxSFTPReadOnlyClient {
    private let sftp: SFTPClient
    /// Each operation fails once the session has gone this long without an answer.
    private let operationTimeout: TimeAmount
    private let leaseState: VoiceMuxSFTPLeaseTeardown
    /// When the session last got an answer. The server answers a session's requests in the order they came, so an
    /// operation can wait behind others (a preview's read behind an upload's writes on a slow link, or the last of a
    /// window of reads): its timeout goes on while the session keeps getting answers, and only a silent session
    /// times out.
    private let activity = VoiceMuxLastActivity()

    fileprivate init(
        sftp: SFTPClient,
        operationTimeout: TimeAmount = .seconds(15),
        leaseState: VoiceMuxSFTPLeaseTeardown
    ) {
        self.sftp = sftp
        self.operationTimeout = operationTimeout
        self.leaseState = leaseState
    }

    func realPath(atPath path: String) async throws -> String {
        try await withOperationTimeout {
            try await sftp.getRealPath(atPath: path)
        }
    }

    func metadata(atPath path: String) async throws -> VoiceMuxSFTPFileMetadata {
        let attributes = try await getAttributes(at: path)
        return VoiceMuxSFTPFileMetadata(
            size: attributes.size,
            permissions: attributes.permissions,
            modificationDate: attributes.accessModificationTime?.modificationTime
        )
    }

    func withFile<ReturnValue: Sendable>(
        atPath path: String,
        knownMetadata: VoiceMuxSFTPFileMetadata?,
        _ operation: @Sendable (VoiceMuxSFTPReadableFile, VoiceMuxSFTPFileMetadata) async throws -> ReturnValue
    ) async throws -> ReturnValue {
        async let fileMetadata = metadata(atPath: path, unlessKnown: knownMetadata)
        let remoteFile = try await openRemoteFile(
            at: path,
            flags: .read
        )
        let readableFile = VoiceMuxSFTPReadableFile { offset, length in
            let buffer = try await withOperationTimeout {
                try await remoteFile.file.read(from: offset, length: length)
            }
            return Data(buffer.readableBytesView)
        }

        let operationResult: Result<ReturnValue, Error>
        do {
            let metadata = try await fileMetadata
            operationResult = .success(try await operation(readableFile, metadata))
        } catch {
            operationResult = .failure(error)
        }

        switch operationResult {
        case .success(let result):
            try await closeRemoteFile(remoteFile)
            return result
        case .failure(let operationError):
            do {
                try await closeRemoteFile(remoteFile)
            } catch {
                VoiceMuxLog.closeFailed(.ssh, "sftp.readOnlyCloseFailed", ["path": path], error: error)
            }
            throw operationError
        }
    }

    func makeDirectory(atPath path: String) async throws -> VoiceMuxSFTPMakeDirectoryResult {
        do {
            try await withOperationTimeout {
                try await sftp.createDirectory(atPath: path)
            }
            return .created
        } catch where isNoSuchFile(error) {
            return .parentMissing
        } catch is SFTPMessage.Status {
            return .refused
        }
    }

    func itemExists(atPath path: String) async throws -> Bool {
        do {
            _ = try await getAttributes(at: path)
            return true
        } catch where isNoSuchFile(error) {
            return false
        }
    }

    func uploadFile(
        from localURL: URL,
        to remotePath: String,
        progress: @escaping VoiceMuxSFTPFileUploadProgressHandler
    ) async throws {
        let localFile = try FileHandle(forReadingFrom: localURL)
        let remoteFile: VoiceMuxCitadelSFTPFileBox
        do {
            remoteFile = try await openRemoteFile(
                at: remotePath,
                flags: [.write, .create, .truncate]
            )
        } catch {
            try? localFile.close()
            throw error
        }

        do {
            try await leaseState.checkActive()
            try await VoiceMuxSFTPUploadWindow(noProgressTimeout: operationTimeout).upload(
                localFile,
                activity: activity,
                onTimeout: { [leaseState] in
                    await leaseState.invalidate()
                },
                progress: progress,
                write: { data, offset in
                    var buffer = ByteBufferAllocator().buffer(capacity: data.count)
                    buffer.writeBytes(data)
                    // At most `VoiceMuxSFTPUploadWindow.defaultWriteLength` bytes, which Citadel sends as one request.
                    try await remoteFile.file.write(buffer, at: offset)
                }
            )
            try await closeRemoteFile(remoteFile)
        } catch let error as VoiceMuxSFTPClientError where error == .operationTimedOut {
            // The session was given up on, so a close would only wait on it too.
            throw error
        } catch {
            try? await closeRemoteFile(remoteFile)
            try await leaseState.checkActive()
            throw error
        }
    }

    func renameFile(from temporaryPath: String, to finalPath: String) async throws {
        try await withOperationTimeout {
            try await sftp.rename(at: temporaryPath, to: finalPath)
        }
    }

    func removeFileIfExists(atPath path: String) async throws {
        do {
            try await withOperationTimeout {
                try await sftp.remove(at: path)
            }
        } catch where isNoSuchFile(error) {
            return
        }
    }

    private func openRemoteFile(
        at remotePath: String,
        flags: SFTPOpenFileFlags
    ) async throws -> VoiceMuxCitadelSFTPFileBox {
        try await withOperationTimeout(
            operation: {
                let file = try await sftp.openFile(
                    filePath: remotePath,
                    flags: flags
                )
                return VoiceMuxCitadelSFTPFileBox(file: file)
            },
            cleanupLateSuccess: { fileBox in
                do {
                    try await fileBox.file.close()
                } catch {
                    VoiceMuxLog.closeFailed(.ssh, "sftp.lateOpenCloseFailed", ["path": remotePath], error: error)
                }
            }
        )
    }

    private func closeRemoteFile(_ fileBox: VoiceMuxCitadelSFTPFileBox) async throws {
        try await withOperationTimeout {
            try await fileBox.file.close()
        }
    }

    private func metadata(
        atPath path: String,
        unlessKnown knownMetadata: VoiceMuxSFTPFileMetadata?
    ) async throws -> VoiceMuxSFTPFileMetadata {
        if let knownMetadata {
            return knownMetadata
        }
        return try await metadata(atPath: path)
    }

    private func getAttributes(at path: String) async throws -> SFTPFileAttributes {
        try await withOperationTimeout {
            try await sftp.getAttributes(at: path)
        }
    }

    private func withOperationTimeout<Value: Sendable>(
        operation: @escaping @Sendable () async throws -> Value,
        cleanupLateSuccess: @escaping @Sendable (Value) async -> Void = { _ in }
    ) async throws -> Value {
        try await leaseState.checkActive()

        do {
            let value = try await VoiceMuxSFTPTimeout.run(
                timeout: operationTimeout,
                extendWhile: { [activity] windowStart in activity.hasRecorded(since: windowStart) },
                operation: { [activity] in
                    defer { activity.record() }
                    return try await operation()
                },
                onTimeout: {
                    await leaseState.invalidate()
                },
                cleanupLateSuccess: cleanupLateSuccess
            )
            try await leaseState.checkActive()
            return value
        } catch {
            try await leaseState.checkActive()
            throw error
        }
    }

    private func isNoSuchFile(_ error: Error) -> Bool {
        guard let status = error as? SFTPMessage.Status else {
            return false
        }
        return status.errorCode == .noSuchFile
    }
}

private final class VoiceMuxCitadelSFTPFileBox: @unchecked Sendable {
    let file: SFTPFile

    init(file: SFTPFile) {
        self.file = file
    }
}


/// The app's kept SFTP sessions, one per server transfer connection.
typealias VoiceMuxTransferSFTPSessions = VoiceMuxSFTPSessionKeeper<VoiceMuxSSHRootKey, VoiceMuxCitadelSFTPClient>

/// SFTP on the server's pooled SSH connection, through the session `sessions` keeps for it: the session claims the
/// connection, as one of its consumers, while it is open.
struct VoiceMuxCitadelSFTPClientProvider: VoiceMuxSFTPUploadClientProvider {
    private let sessions: VoiceMuxTransferSFTPSessions
    private let rootKey: VoiceMuxSSHRootKey
    private let openSession: @Sendable () async throws -> VoiceMuxTransferSFTPSessions.Session

    init(
        sshRootService: VoiceMuxSSHRootService,
        sessions: VoiceMuxTransferSFTPSessions,
        rootKey: VoiceMuxSSHRootKey,
        rootConfiguration: VoiceMuxSSHRootConfiguration,
        operationTimeout: TimeAmount
    ) {
        self.sessions = sessions
        self.rootKey = rootKey
        self.openSession = {
            try await Self.openSession(
                sshRootService: sshRootService,
                rootKey: rootKey,
                rootConfiguration: rootConfiguration,
                operationTimeout: operationTimeout
            )
        }
    }

    func withClient<ReturnValue: Sendable>(
        _ operation: @Sendable (VoiceMuxCitadelSFTPClient) async throws -> ReturnValue
    ) async throws -> ReturnValue {
        try await VoiceMuxShortLivedSFTPClientProvider(openLease: { try await openClientLease() }).withClient(operation)
    }

    /// A client the caller holds, keeping the session open, until it closes the lease.
    func openClientLease() async throws -> VoiceMuxSFTPClientLease<VoiceMuxCitadelSFTPClient> {
        try await sessions.lease(for: rootKey, open: openSession)
    }

    func withUploadTurn<ReturnValue: Sendable>(
        _ upload: @Sendable (VoiceMuxCitadelSFTPClient) async throws -> ReturnValue
    ) async throws -> ReturnValue {
        try await sessions.withUploadTurn(for: rootKey) {
            try await withClient(upload)
        }
    }

    func prepare() async {
        do {
            try await openClientLease().close()
        } catch {
            VoiceMuxLog.warning(.ssh, "sftp.prepareFailed", error: error)
        }
    }

    private static func openSession(
        sshRootService: VoiceMuxSSHRootService,
        rootKey: VoiceMuxSSHRootKey,
        rootConfiguration: VoiceMuxSSHRootConfiguration,
        operationTimeout: TimeAmount
    ) async throws -> VoiceMuxTransferSFTPSessions.Session {
        let claimedRoot = try await sshRootService.claimRoot(
            for: rootKey,
            consumer: .sftp,
            configuration: rootConfiguration,
            trace: VoiceMuxTransportStartupTrace(flowID: nil)
        )

        do {
            let sftpOpenStartedAt = GhosttyRuntimeTrace.latencyEnabled ? GhosttyRuntimeTrace.nowNanos() : nil
            GhosttyRuntimeTrace.latency("sftp.open begin host=\(rootConfiguration.host):\(rootConfiguration.port)")
            // The SFTP subsystem takes one of the server's sessions, so a refused or unanswered start moves the
            // claim to another of the server's connections, as an exec session's does.
            let sftp = try await claimedRoot.openSession(trace: VoiceMuxTransportStartupTrace(flowID: nil)) { root in
                try await root.withOpenDeadline(
                    {
                        try await SFTPClient.open(overAuthenticatedSSHChannel: root.rootChannel)
                    },
                    cleanupLateSuccess: { sftp in
                        do {
                            try await sftp.close()
                        } catch {
                            VoiceMuxLog.closeFailed(.ssh, "sftp.lateOpenSessionCloseFailed", error: error)
                        }
                    }
                )
            }
            if let sftpOpenStartedAt {
                GhosttyRuntimeTrace.latency(
                    "sftp.open end host=\(rootConfiguration.host):\(rootConfiguration.port) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: sftpOpenStartedAt))"
                )
            }
            let leaseState = VoiceMuxSFTPLeaseTeardown(
                closeChild: {
                    try await VoiceMuxSFTPTimeout.run(
                        timeout: operationTimeout,
                        operation: {
                            try await sftp.close()
                        }
                    )
                },
                releaseRoot: { disposition in
                    await claimedRoot.release(disposition)
                }
            )
            let client = VoiceMuxCitadelSFTPClient(
                sftp: sftp,
                operationTimeout: operationTimeout,
                leaseState: leaseState
            )
            return VoiceMuxTransferSFTPSessions.Session(
                client: client,
                isUsable: {
                    let isInvalidated = await leaseState.isInvalidated
                    return sftp.isActive && !isInvalidated
                },
                close: {
                    do {
                        try await leaseState.close()
                    } catch {
                        VoiceMuxLog.closeFailed(.ssh, "sftp.sessionCloseFailed", error: error)
                    }
                }
            )
        } catch {
            await claimedRoot.release(.invalidated)
            throw error
        }
    }
}

/// What a preview that failed to load says: the server's SFTP refusal in words, not Citadel's raw status error.
enum TerminalPreviewFailureMessage {
    static let generic = "Couldn't open this file."

    /// The message for `error`, logging what went wrong (the SFTP status, or the error's type), never the path.
    static func text(for error: Error) -> String {
        if let status = error as? SFTPMessage.Status {
            VoiceMuxLog.info(.ui, "preview.failed", ["sftpStatus": status.errorCode.rawValue])
            return text(forSFTPStatus: status.errorCode.rawValue)
        }
        // A failure of our own says what happened in words already.
        if error is LocalizedError {
            VoiceMuxLog.info(.ui, "preview.failed", ["error": String(describing: type(of: error))])
            return error.localizedDescription
        }
        let nsError = error as NSError
        VoiceMuxLog.info(.ui, "preview.failed", ["domain": nsError.domain, "code": nsError.code])
        return generic
    }

    /// The message for an SFTP status code (`SSH_FX_*`).
    static func text(forSFTPStatus code: UInt32) -> String {
        switch code {
        case SFTPStatusCode.noSuchFile.rawValue: "No such file on the server."
        case SFTPStatusCode.permissionDenied.rawValue: "You don't have permission to open this file."
        case SFTPStatusCode.noConnection.rawValue, SFTPStatusCode.connectionLost.rawValue:
            "The connection to the server was lost."
        default: generic
        }
    }
}
