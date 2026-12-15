import Combine
import Foundation
import SwiftUI

// SSH authentication and the identity credentials a server's setup saves, replaces or restores.
extension VoiceMuxRootModel {
    /// Runs `command` on a saved server over SSH with its saved credentials, as discovery connects, sending
    /// `stdin`. The command and its output are the caller's to keep out of the logs.
    func runSSHCommand(
        onServer id: SavedServer.ID, command: String, stdin: Data?
    ) async throws -> VoiceMuxSSHExecResult {
        guard let server = library.server(id: id) else { throw SavedServerLookupError.notFound }
        let sshAuth = try await resolveSSHAuth(for: server)
        let target = target(server: server, workspace: SavedWorkspace(serverID: server.id, sessionName: ""), sshAuth: sshAuth)
        return try await dependencies.runSSHCommand(for: target, command: command, stdin: stdin)
    }

    func resolveSSHAuth(for server: SavedServer) async throws -> ResolvedSSHAuth {
        do {
            let auth = try await SSHAuthResolver(
                credentialStore: dependencies.credentialStore
            ).resolve(server: server, in: library)
            let method = switch auth.credential {
            case .password: "password"
            case .privateKey: "privateKey"
            case .none: "none"
            }
            logger.log(.info, .ssh, "auth.resolved", ["server_id": server.id.uuidString, "method": method])
            return auth
        } catch {
            logger.log(.error, .ssh, "auth.resolveFailed", ["server_id": server.id.uuidString], error: error)
            throw error
        }
    }

    func resolvedSSHAuth(
        from draft: ValidatedTmuxServerDraft,
        identityCredential: SSHIdentityCredentialPair
    ) throws -> ResolvedSSHAuth {
        switch identityCredential.credential {
        case .some(.password(let password)):
            return .password(
                username: draft.username,
                password: password,
                identityID: identityCredential.identity.id,
                displayLabel: identityCredential.identity.name
            )
        case .some(.privateKey(let credential)):
            return try .privateKey(
                username: draft.username,
                credential: credential,
                identityID: identityCredential.identity.id,
                displayLabel: identityCredential.identity.name
            )
        case .none:
            return .none(
                username: draft.username,
                identityID: identityCredential.identity.id,
                displayLabel: identityCredential.identity.name
            )
        }
    }

    /// What the add-server alert says went wrong, in the words the server's page and its sessions use; never the
    /// error's own text. `host` is the address being added: one on the home network may be one iOS hasn't been
    /// allowed to reach.
    nonisolated static func newServerVerificationMessage(for error: any Error, host: String) -> String {
        if let accessError = error as? SSHAccessVerificationError {
            return accessError.localizedDescription
        }
        if let tailscaleCheckError = error as? TailscaleSSHCheckError {
            return tailscaleCheckError.localizedDescription
        }
        if let deviceKeyError = error as? SecureEnclaveSSHError {
            return deviceKeyError.localizedDescription
        }

        let reason = GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(error)
        switch reason.kind {
        case .serverUnreachable:
            let sentence = ErrorCopy.unreachable.sentence
            return LocalNetworkHost.contains(host) ? "\(sentence) \(ErrorCopy.localNetworkHint)" : sentence
        case .authentication:
            return ErrorCopy.newCredentialsRejected.sentence
        case .backendUnavailable(let backend):
            return reason.backendProblem.map { ErrorCopy.backend($0, backend).sentence } ?? reason.message
        case .hostKey:
            return "VoiceMux couldn’t verify the server’s key."
        case .verificationExpired, .sessionEnded, .transportIO, .profile, .remoteExit, .runtime, .userClosed,
             .unknown:
            return ErrorCopy.couldNotConnect.sentence
        }
    }

    struct SSHIdentityCredentialPair {
        let identity: SSHIdentity
        let credential: SSHCredential?
    }

    func makeIdentityCredentialPair(
        from draft: ValidatedTmuxServerDraft
    ) throws -> SSHIdentityCredentialPair {
        switch draft.credential {
        case .password(let password):
            let identity = SSHIdentity(
                name: draft.displayName,
                authenticationKind: .password
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .password(password)
            )

        case .privateKey(let credential):
            let inspection = try credential.inspect()
            let identity = SSHIdentity(
                name: draft.displayName,
                authenticationKind: .privateKey,
                publicFingerprint: inspection.publicFingerprint
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .privateKey(credential)
            )

        case .none:
            let identity = SSHIdentity(
                name: draft.displayName,
                authenticationKind: .none
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: nil
            )
        }
    }

    func makeUpdatedIdentityCredentialPair(
        from draft: ValidatedTmuxServerDraft,
        existingIdentity: SSHIdentity
    ) throws -> SSHIdentityCredentialPair {
        switch draft.credential {
        case .password(let password):
            let identity = SSHIdentity(
                id: existingIdentity.id,
                name: draft.displayName,
                authenticationKind: .password
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .password(password)
            )

        case .privateKey(let credential):
            let inspection = try credential.inspect()
            let identity = SSHIdentity(
                id: existingIdentity.id,
                name: draft.displayName,
                authenticationKind: .privateKey,
                publicFingerprint: inspection.publicFingerprint
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: .privateKey(credential)
            )

        case .none:
            let identity = SSHIdentity(
                id: existingIdentity.id,
                name: draft.displayName,
                authenticationKind: .none
            )
            return SSHIdentityCredentialPair(
                identity: identity,
                credential: nil
            )
        }
    }

    func privateKeyValidation(from error: Error) -> TmuxConnectionDraftValidation {
        var validation = TmuxConnectionDraftValidation.empty
        if let error = error as? SSHPrivateKeyInspectionError {
            validation.privateKey = error.localizedDescription
        } else {
            validation.privateKey = "Private key could not be read."
        }
        return validation
    }

    func loadDraftIdentityCredential(
        for server: SavedServer
    ) async throws -> (SSHIdentity, SSHCredential?) {
        guard let identity = library.identity(id: server.identityID) else {
            throw SSHAuthResolverError.missingIdentity(server.identityID)
        }
        if identity.authenticationKind == .none {
            return (identity, nil)
        }
        guard let credential = try await dependencies.credentialStore.loadCredential(
            identityID: identity.id
        ) else {
            // The saved key isn't on this device, as a key made on another one isn't: the form opens without
            // it, to add one.
            return (identity, nil)
        }
        guard identity.authenticationKind == credential.authenticationKind else {
            throw SSHAuthResolverError.credentialKindMismatch(
                identityID: identity.id,
                expected: identity.authenticationKind,
                actual: credential.authenticationKind
            )
        }
        return (identity, credential)
    }

    func replaceCredential(
        _ credential: SSHCredential?,
        identityID: SSHIdentity.ID
    ) async throws {
        if let credential {
            try await dependencies.credentialStore.saveCredential(
                credential,
                identityID: identityID
            )
        } else {
            try await dependencies.credentialStore.deleteCredential(identityID: identityID)
        }
    }

    func cleanupCreatedCredential(
        _ identity: SSHIdentity,
        savedCredential: Bool
    ) async {
        if savedCredential {
            do {
                try await dependencies.credentialStore.deleteCredential(identityID: identity.id)
            } catch {
                VoiceMuxLog.warning(.settings, "credential.cleanupFailed", error: error)
            }
        }
    }

    func restoreCredential(
        _ credential: SSHCredential?,
        identityID: SSHIdentity.ID
    ) async {
        do {
            if let credential {
                try await dependencies.credentialStore.saveCredential(
                    credential,
                    identityID: identityID
                )
            } else {
                try await dependencies.credentialStore.deleteCredential(identityID: identityID)
            }
        } catch {
            VoiceMuxLog.error(.settings, "credential.restoreFailed", error: error)
        }
    }

    func restoreIdentity(_ identity: SSHIdentity) async {
        do {
            try await dependencies.profileRepository.saveIdentity(identity)
        } catch {
            VoiceMuxLog.error(.settings, "identity.restoreFailed", error: error)
        }
    }

    func target(
        server: SavedServer,
        workspace: SavedWorkspace,
        sshAuth: ResolvedSSHAuth
    ) -> SessionTarget {
        SessionTarget(
            server: server,
            workspace: workspace,
            sshAuth: sshAuth,
            terminalSettings: effectiveTerminalSettings(serverID: server.id)
        )
    }
}
