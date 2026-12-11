import Foundation

struct VoiceMuxLibrarySSHPrewarmCandidate: Equatable, Sendable {
    let server: SavedServer
    let workspace: SavedWorkspace
}

enum VoiceMuxLibrarySSHPrewarmSkipReason: String, Equatable, Sendable {
    case staleGeneration = "stale_generation"
    case staleContext = "stale_context"
    case staleCandidate = "stale_candidate"
    case activeServer = "active_server"
    case interactiveAuthentication = "interactive_authentication"
    case missingAuth = "missing_auth"
    case staleTarget = "stale_target"
}

enum VoiceMuxLibrarySSHPrewarmEligibility: Equatable, Sendable {
    case eligible(SessionTarget)
    case skipped(VoiceMuxLibrarySSHPrewarmSkipReason)
}

/// What a prewarm held when it prepared a connection: the scheduling generation, the candidate and its target.
struct VoiceMuxLibrarySSHPrewarmCapture: Equatable, Sendable {
    let generation: UInt64
    let candidate: VoiceMuxLibrarySSHPrewarmCandidate
    let target: SessionTarget
}

/// The library as it is once the connection is prepared: the generation, whether the library still shows, the
/// candidate's server and workspace as saved now (nil when gone), the target they resolve to now (nil when its
/// authentication didn't resolve) and whether a session already runs on that server.
struct VoiceMuxLibrarySSHPrewarmCurrent: Equatable, Sendable {
    let generation: UInt64
    let isLibraryVisible: Bool
    let server: SavedServer?
    let workspace: SavedWorkspace?
    let target: SessionTarget?
    let hasActiveSessionOnServer: Bool
}

enum VoiceMuxLibrarySSHPrewarmPlanner {
    static func candidates(
        in snapshot: ConnectionLibrarySnapshot,
        excludingServerIDs excludedServerIDs: Set<SavedServer.ID> = [],
        limit: Int
    ) -> [VoiceMuxLibrarySSHPrewarmCandidate] {
        guard limit > 0 else { return [] }

        var seenServerIDs = Set<SavedServer.ID>()
        var candidates: [VoiceMuxLibrarySSHPrewarmCandidate] = []
        let recentWorkspaces = snapshot.workspaces.sorted { lhs, rhs in
            if lhs.lastOpenedAt != rhs.lastOpenedAt {
                return lhs.lastOpenedAt > rhs.lastOpenedAt
            }

            return lhs.sessionName.localizedStandardCompare(rhs.sessionName) == .orderedAscending
        }

        for workspace in recentWorkspaces {
            guard candidates.count < limit else { break }
            guard let server = snapshot.server(id: workspace.serverID) else { continue }
            guard !excludedServerIDs.contains(server.id) else { continue }
            guard !seenServerIDs.contains(server.id) else { continue }

            seenServerIDs.insert(server.id)
            candidates.append(VoiceMuxLibrarySSHPrewarmCandidate(server: server, workspace: workspace))
        }

        return candidates
    }

    static func eligibility(
        captured: VoiceMuxLibrarySSHPrewarmCapture,
        current: VoiceMuxLibrarySSHPrewarmCurrent
    ) -> VoiceMuxLibrarySSHPrewarmEligibility {
        let candidate = captured.candidate
        guard captured.generation == current.generation else {
            return .skipped(.staleGeneration)
        }
        guard current.isLibraryVisible else {
            return .skipped(.staleContext)
        }
        guard
            let currentServer = current.server,
            let currentWorkspace = current.workspace,
            currentServer.id == candidate.server.id,
            currentWorkspace.id == candidate.workspace.id,
            currentWorkspace.serverID == currentServer.id
        else {
            return .skipped(.staleCandidate)
        }
        guard !current.hasActiveSessionOnServer else {
            return .skipped(.activeServer)
        }
        guard let currentTarget = current.target else {
            return .skipped(.missingAuth)
        }

        guard captured.target.canReusePreparedTransport(for: currentTarget) else {
            return .skipped(.staleTarget)
        }

        return .eligible(captured.target)
    }
}
