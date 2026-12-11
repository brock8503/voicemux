import Foundation

struct VoiceMuxLibrarySSHPrewarmCurrentContext: Sendable {
    let snapshot: ConnectionLibrarySnapshot
    let isLibraryVisible: Bool
    let activeServerIDs: Set<SavedServer.ID>
    /// Each server's settings, as a session opened on it now would get them.
    let terminalSettings: VoiceMuxLibrarySSHPrewarmCoordinator.TerminalSettingsProvider
}

@MainActor
final class VoiceMuxLibrarySSHPrewarmCoordinator {
    typealias AuthResolver = @Sendable (
        _ server: SavedServer,
        _ snapshot: ConnectionLibrarySnapshot
    ) async throws -> ResolvedSSHAuth
    typealias SSHConnectionPrewarmer = @Sendable (SessionTarget) async -> Void
    typealias CurrentContextProvider = @MainActor @Sendable () -> VoiceMuxLibrarySSHPrewarmCurrentContext?
    typealias EligibleTargetHandler = @MainActor @Sendable (SessionTarget) -> Void
    /// A server's settings, so a prewarmed target matches the one its session opens with.
    typealias TerminalSettingsProvider = @Sendable (SavedServer.ID) -> TerminalSettings

    private let limit: Int
    private let authResolver: AuthResolver
    private let sshConnectionPrewarmer: SSHConnectionPrewarmer
    private let logger: VoiceMuxLogger
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    init(
        limit: Int,
        authResolver: @escaping AuthResolver,
        sshConnectionPrewarmer: @escaping SSHConnectionPrewarmer,
        logger: VoiceMuxLogger = .shared
    ) {
        self.limit = limit
        self.authResolver = authResolver
        self.sshConnectionPrewarmer = sshConnectionPrewarmer
        self.logger = logger
    }

    deinit {
        task?.cancel()
    }

    func schedule(
        snapshot: ConnectionLibrarySnapshot,
        activeServerIDs: Set<SavedServer.ID>,
        terminalSettings: @escaping TerminalSettingsProvider,
        currentContext: @escaping CurrentContextProvider,
        onEligibleTarget: @escaping EligibleTargetHandler
    ) {
        let candidates = VoiceMuxLibrarySSHPrewarmPlanner.candidates(
            in: snapshot,
            excludingServerIDs: activeServerIDs,
            limit: limit
        )
        guard !candidates.isEmpty else {
            cancel()
            return
        }

        cancel()
        let capturedGeneration = generation
        let authResolver = authResolver
        let sshConnectionPrewarmer = sshConnectionPrewarmer
        let logger = logger
        // As Home's session lists: the connection it warms is the one they and a tap use.
        task = Task.detached(priority: .userInitiated) { [weak self] in
            GhosttyRuntimeTrace.latency("library.prewarm scheduled count=\(candidates.count)")
            for candidate in candidates {
                guard !Task.isCancelled else { return }
                do {
                    let sshAuth = try await authResolver(candidate.server, snapshot)
                    let target = SessionTarget(
                        server: candidate.server,
                        workspace: candidate.workspace,
                        sshAuth: sshAuth,
                        terminalSettings: terminalSettings(candidate.server.id)
                    )
                    guard target.sshAuth.credential != .none else {
                        await self?.traceSkipped(
                            candidate: candidate,
                            reason: VoiceMuxLibrarySSHPrewarmSkipReason
                                .interactiveAuthentication.rawValue
                        )
                        continue
                    }
                    await sshConnectionPrewarmer(target)
                    guard !Task.isCancelled else { return }
                    await self?.prepareIfStillEligible(
                        authResolver: authResolver,
                        candidate: candidate,
                        target: target,
                        capturedGeneration: capturedGeneration,
                        currentContext: currentContext,
                        onEligibleTarget: onEligibleTarget
                    )
                } catch is SSHAuthResolverError {
                    await self?.traceSkipped(
                        candidate: candidate,
                        reason: VoiceMuxLibrarySSHPrewarmSkipReason.missingAuth.rawValue
                    )
                } catch is CancellationError {
                    return
                } catch {
                    logger.log(
                        .warning, .ssh, "library.prewarmFailed",
                        ["server_id": candidate.server.id.uuidString], error: error
                    )
                }
            }
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    private func prepareIfStillEligible(
        authResolver: AuthResolver,
        candidate: VoiceMuxLibrarySSHPrewarmCandidate,
        target: SessionTarget,
        capturedGeneration: UInt64,
        currentContext: CurrentContextProvider,
        onEligibleTarget: EligibleTargetHandler
    ) async {
        guard let context = currentContext() else { return }
        let currentServer = context.snapshot.server(id: candidate.server.id)
        let currentWorkspace = context.snapshot.workspace(id: candidate.workspace.id)
        let hasActiveSessionOnServer = currentServer.map {
            context.activeServerIDs.contains($0.id)
        } ?? false
        let currentTarget: SessionTarget?
        if let currentServer, let currentWorkspace {
            do {
                currentTarget = SessionTarget(
                    server: currentServer,
                    workspace: currentWorkspace,
                    sshAuth: try await authResolver(currentServer, context.snapshot),
                    terminalSettings: context.terminalSettings(currentServer.id)
                )
            } catch {
                currentTarget = nil
            }
        } else {
            currentTarget = nil
        }

        switch VoiceMuxLibrarySSHPrewarmPlanner.eligibility(
            capturedGeneration: capturedGeneration,
            currentGeneration: generation,
            isLibraryVisible: context.isLibraryVisible,
            candidate: candidate,
            capturedTarget: target,
            currentServer: currentServer,
            currentWorkspace: currentWorkspace,
            currentTarget: currentTarget,
            currentTerminalSettings: context.terminalSettings(candidate.server.id),
            hasActiveSessionOnServer: hasActiveSessionOnServer
        ) {
        case .eligible(let eligibleTarget):
            onEligibleTarget(eligibleTarget)
        case .skipped(let reason):
            traceSkipped(candidate: candidate, reason: reason.rawValue)
        }
    }

    private func traceSkipped(
        candidate: VoiceMuxLibrarySSHPrewarmCandidate,
        reason: String
    ) {
        GhosttyRuntimeTrace.latency(
            "library.prewarm skipped reason=\(reason) serverID=\(candidate.server.id.uuidString) workspaceID=\(candidate.workspace.id.uuidString)"
        )
    }
}
