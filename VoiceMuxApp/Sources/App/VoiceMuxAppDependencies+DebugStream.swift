import Foundation

extension VoiceMuxAppDependencies {
    /// The client debug stream's SFTP to the target server, on its transfer connection like attachments.
    func makeDebugSFTP(for target: SessionTarget) -> TmuxDebugSFTP? {
        guard sharesDebugStream else { return nil }
        let provider = VoiceMuxCitadelSFTPClientProvider(
            sshRootService: sshRootService,
            sessions: sftpSessions,
            rootKey: VoiceMuxSSHRootKey(target: target, purpose: .transfer),
            rootConfiguration: Self.transferSSHRootConfiguration(
                for: target,
                trustedHostStore: trustedHostStore,
                tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker
            ),
            operationTimeout: VoiceMuxConnectionTimeouts.sftpOperation
        )
        return { operation in try await provider.withClient { try await operation($0) } }
    }
}
