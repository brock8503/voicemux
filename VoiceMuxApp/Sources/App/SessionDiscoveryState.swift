import Foundation

/// One backend's discovery on one server.
struct SessionDiscoveryState: Equatable {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed
    }

    static let idle = SessionDiscoveryState(
        phase: .idle,
        lastSuccessfulSessions: nil,
        hostKeyChallenge: nil,
        problem: nil,
        executablePath: nil
    )

    let phase: Phase
    let lastSuccessfulSessions: [DiscoveredSession]?
    let hostKeyChallenge: SSHHostKeyTrustChallenge?
    /// Why the last refresh failed, when it was the backend's program on the server.
    let problem: BackendProblem?
    /// Where the last refresh found the backend's program, when it listed its sessions.
    let executablePath: String?
    /// Why the last refresh failed, when it wasn't the backend's program or the host key.
    var failure: ServerCheckFailure? = nil
    /// The backend's first refresh runs and, for at most `VoiceMuxRootModel.firstSessionListWait`, its saved
    /// sessions wait for it (`SessionReconciliation.includesSavedWorkspace`).
    var withholdsSavedSessions = false

    var sessions: [DiscoveredSession] {
        lastSuccessfulSessions ?? []
    }

    var sessionNames: [String] {
        sessions.map(\.name)
    }

    var isLoading: Bool {
        phase == .loading
    }

    func startingRefresh() -> Self {
        Self(
            phase: .loading,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: nil,
            problem: nil,
            executablePath: nil,
            withholdsSavedSessions: lastSuccessfulSessions == nil
        )
    }

    /// The first refresh took longer than its saved sessions wait: they show while it runs.
    func releasingSavedSessions() -> Self {
        var state = self
        state.withholdsSavedSessions = false
        return state
    }

    func finishingRefresh(with listing: SessionListing) -> Self {
        Self(
            phase: .loaded,
            lastSuccessfulSessions: listing.sessions,
            hostKeyChallenge: nil,
            problem: nil,
            executablePath: listing.executablePath
        )
    }

    func failingRefresh(
        hostKeyChallenge: SSHHostKeyTrustChallenge? = nil,
        problem: BackendProblem? = nil,
        failure: ServerCheckFailure = .other
    ) -> Self {
        Self(
            phase: .failed,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: hostKeyChallenge,
            problem: problem,
            executablePath: nil,
            failure: hostKeyChallenge == nil && problem == nil ? failure : nil
        )
    }

    func cancellingRefresh() -> Self {
        guard let lastSuccessfulSessions else { return .idle }
        return Self(
            phase: .loaded,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: nil,
            problem: nil,
            executablePath: nil
        )
    }

    /// A session that just opened exists and runs, whatever the last list said.
    func confirmingExistingSession(named sessionName: String) -> Self {
        guard var lastSuccessfulSessions else { return self }
        let running = DiscoveredSession(name: sessionName, isRunning: true)
        if let index = lastSuccessfulSessions.firstIndex(where: { $0.name == sessionName }) {
            guard !lastSuccessfulSessions[index].isRunning else { return self }
            lastSuccessfulSessions[index] = running
        } else {
            lastSuccessfulSessions.append(running)
        }
        return Self(
            phase: phase,
            lastSuccessfulSessions: lastSuccessfulSessions,
            hostKeyChallenge: hostKeyChallenge,
            problem: problem,
            executablePath: executablePath,
            failure: failure
        )
    }
}

/// A server id that isn't in the library, as when it was deleted meanwhile.
enum SavedServerLookupError: Error, Equatable {
    case notFound
}

/// Why a server's sessions couldn't be listed, for a reason that isn't tmux's or the host key's.
enum ServerCheckFailure: Equatable, Sendable {
    /// Nothing answered at the server's address.
    case unreachable
    /// Nothing answered, and the phone has no usable network.
    case offline
    /// The server turned the saved credentials down.
    case authentication
    /// The connection failed some other way.
    case other

    init(_ error: any Error) {
        switch GhosttyTerminalDisconnectReasonClassifier.transportStartFailure(error).kind {
        case .serverUnreachable: self = .unreachable
        case .authentication: self = .authentication
        default: self = .other
        }
    }

    /// Unreachable reads as offline when the phone has no usable network.
    func markingOffline(isNetworkUsable: Bool) -> Self {
        self == .unreachable && !isNetworkUsable ? .offline : self
    }

    /// The server page's line for it, in the words the terminal's panel and the add-server alert use.
    var message: String {
        switch self {
        case .unreachable: ErrorCopy.unreachable.sentence
        case .offline: "\(ErrorCopy.offline.title), so this server can’t be checked."
        case .authentication: ErrorCopy.credentialsRejected.sentence
        case .other: "Couldn’t check this server, so its other sessions aren’t listed."
        }
    }
}

/// Discovery on one server.
struct ServerSessionDiscovery: Equatable {
    static let idle = ServerSessionDiscovery(tmux: .idle)

    var tmux: SessionDiscoveryState

    subscript(backend: SessionBackend) -> SessionDiscoveryState {
        get {
            switch backend {
            case .tmux: tmux
            }
        }
        set {
            switch backend {
            case .tmux: tmux = newValue
            }
        }
    }

    var hostKeyChallenge: SSHHostKeyTrustChallenge? {
        tmux.hostKeyChallenge
    }

    var isLoading: Bool {
        tmux.isLoading
    }

    var isIdle: Bool {
        tmux.phase == .idle
    }

    /// Whether the server's sessions haven't been listed: discovery hasn't run, or a cancelled refresh ended
    /// before its result.
    var hasIdleBackend: Bool {
        tmux.phase == .idle
    }

    func mapping(_ transform: (SessionDiscoveryState) -> SessionDiscoveryState) -> Self {
        Self(tmux: transform(tmux))
    }

    var notices: ServerDiscoveryNotices {
        if let hostKeyChallenge {
            return ServerDiscoveryNotices(hostKey: hostKeyChallenge, checkFailed: false, backendProblems: [:])
        }
        let checkFailed = tmux.phase == .failed && tmux.problem == nil
        var backendProblems: [SessionBackend: BackendProblem] = [:]
        if tmux.phase == .failed {
            backendProblems[.tmux] = tmux.problem
        }
        return ServerDiscoveryNotices(
            hostKey: nil,
            checkFailed: checkFailed,
            backendProblems: backendProblems,
            checkFailure: checkFailed ? tmux.failure ?? .other : nil
        )
    }
}

/// What a server's discovery has to say, each where it applies: a host key to review at the top of the
/// server page, a server that couldn't be checked after its saved sessions, and a backend's own problem on
/// that backend's saved sessions and where its path is set. A backend missing from a server where none of its
/// sessions is saved shows nowhere on the server page: most servers have only one of the two.
struct ServerDiscoveryNotices: Equatable {
    static let none = ServerDiscoveryNotices(hostKey: nil, checkFailed: false, backendProblems: [:])

    /// Nothing on the server can be checked until it's reviewed.
    let hostKey: SSHHostKeyTrustChallenge?
    /// Neither backend could be checked, for a reason that isn't either backend's: the server didn't answer,
    /// signing in failed, or the connection dropped.
    let checkFailed: Bool
    let backendProblems: [SessionBackend: BackendProblem]
    /// Why the server couldn't be checked, when `checkFailed`.
    var checkFailure: ServerCheckFailure? = nil

    /// Nothing that can run was found for either backend, on Automatic or at the path set.
    var isNeitherBackendInstalled: Bool {
        backendProblems[.tmux]?.isNotFound == true
    }

    /// No session on the server could be listed.
    var isServerUnchecked: Bool {
        hostKey != nil || checkFailed
    }

    /// Whether the server page shows a backend's problem: on that backend's saved sessions, or as one line when
    /// neither backend is installed.
    func showsBackendProblem(savedBackends: Set<SessionBackend>) -> Bool {
        isNeitherBackendInstalled || backendProblems.keys.contains(where: savedBackends.contains)
    }
}

enum SessionReconciliation {
    /// Hides a saved session once its backend's discovery succeeds without listing it, and while the backend's
    /// first discovery runs, for up to `VoiceMuxRootModel.firstSessionListWait`: until then nothing says the
    /// session still exists, and one tmux lost (to a crash, or killed from elsewhere) would show, and count on its
    /// server's row, only to drop out when the list came. A backend whose discovery hasn't run, failed, or is slower
    /// than that shows them all, to try. Each backend's discovery says nothing about the other's sessions.
    static func includesSavedWorkspace(
        _ workspace: SavedWorkspace,
        discoveries: [SavedServer.ID: ServerSessionDiscovery]
    ) -> Bool {
        guard let discovery = discoveries[workspace.serverID]?[workspace.backend] else { return true }
        guard let sessions = discovery.lastSuccessfulSessions else { return !discovery.withholdsSavedSessions }
        return sessions.contains { $0.name == workspace.sessionName }
    }

    /// Whether `serverID`'s first list of sessions is out and its saved sessions wait for it
    /// (`includesSavedWorkspace`): how many sessions it has isn't known yet, so its row shows no count.
    static func awaitsFirstList(
        on serverID: SavedServer.ID,
        discoveries: [SavedServer.ID: ServerSessionDiscovery]
    ) -> Bool {
        guard let discovery = discoveries[serverID] else { return false }
        return discovery.tmux.lastSuccessfulSessions == nil && discovery.tmux.withholdsSavedSessions
    }
}
