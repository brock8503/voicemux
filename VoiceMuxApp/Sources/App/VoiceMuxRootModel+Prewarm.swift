import Foundation

// Opening SSH to the library's servers ahead of a tap.
extension VoiceMuxRootModel {
    private static let libraryPrewarmServerLimit = 3

    /// Prewarms SSH to up to `libraryPrewarmServerLimit` servers, resolving each one's auth from the credential store.
    static func makeLibraryPrewarmCoordinator(
        dependencies: VoiceMuxAppDependencies,
        logger: VoiceMuxLogger
    ) -> VoiceMuxLibrarySSHPrewarmCoordinator {
        VoiceMuxLibrarySSHPrewarmCoordinator(
            limit: libraryPrewarmServerLimit,
            authResolver: { server, snapshot in
                try await SSHAuthResolver(
                    credentialStore: dependencies.credentialStore
                ).resolve(server: server, in: snapshot)
            },
            sshConnectionPrewarmer: { target in
                await dependencies.prewarmSSHConnection(for: target)
            },
            logger: logger
        )
    }
}
