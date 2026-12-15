import CryptoKit
import Foundation

enum SSHAuthenticationKind: String, Codable, Sendable {
    case password
    case privateKey
    case none
}

struct SSHIdentity: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var name: String
    var authenticationKind: SSHAuthenticationKind
    var publicFingerprint: String?

    init(
        id: UUID = UUID(),
        name: String,
        authenticationKind: SSHAuthenticationKind,
        publicFingerprint: String? = nil
    ) {
        self.id = id
        self.name = name
        self.authenticationKind = authenticationKind
        self.publicFingerprint = publicFingerprint
    }
}

struct ResolvedSSHAuth: Equatable, Sendable {
    enum Credential: Equatable, Sendable {
        case password(String)
        case privateKey(SSHPrivateKeyCredential)
        case none
    }

    let identityID: UUID
    let username: String
    let displayLabel: String
    let authFingerprint: String
    let credential: Credential

    private init(
        identityID: UUID,
        username: String,
        displayLabel: String,
        authFingerprint: String,
        credential: Credential
    ) {
        self.identityID = identityID
        self.username = username
        self.displayLabel = displayLabel
        self.authFingerprint = authFingerprint
        self.credential = credential
    }

    static func password(
        username: String,
        password: String,
        identityID: UUID,
        displayLabel: String
    ) -> ResolvedSSHAuth {
        ResolvedSSHAuth(
            identityID: identityID,
            username: username,
            displayLabel: displayLabel,
            authFingerprint: "password:\(fingerprint(password))",
            credential: .password(password)
        )
    }

    static func privateKey(
        username: String,
        credential: SSHPrivateKeyCredential,
        identityID: UUID,
        displayLabel: String
    ) throws -> ResolvedSSHAuth {
        let inspection = try credential.inspect()
        return ResolvedSSHAuth(
            identityID: identityID,
            username: username,
            displayLabel: displayLabel,
            authFingerprint: [
                "private-key",
                inspection.publicFingerprint,
                fingerprint(credential.passphrase ?? ""),
            ].joined(separator: ":"),
            credential: .privateKey(credential)
        )
    }

    static func none(
        username: String,
        identityID: UUID,
        displayLabel: String
    ) -> ResolvedSSHAuth {
        ResolvedSSHAuth(
            identityID: identityID,
            username: username,
            displayLabel: displayLabel,
            authFingerprint: "none",
            credential: .none
        )
    }

    private static func fingerprint(_ secret: String) -> String {
        SHA256.hash(data: Data(secret.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

struct SavedServer: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    var displayName: String
    var host: String
    var port: Int
    var username: String
    var identityID: SSHIdentity.ID
    var tmuxExecutablePath: String?
    /// Whether the server's `@voicemux-*` tmux options apply to its sessions. On unless the server opts out.
    var usesTmuxConfig: Bool

    init(
        id: UUID = UUID(),
        displayName: String,
        host: String,
        port: Int = 22,
        username: String,
        identityID: SSHIdentity.ID,
        tmuxExecutablePath: String? = nil,
        usesTmuxConfig: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host
        self.port = port
        self.username = username
        self.identityID = identityID
        self.tmuxExecutablePath = tmuxExecutablePath
        self.usesTmuxConfig = usesTmuxConfig
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, host, port, username, identityID, tmuxExecutablePath, usesTmuxConfig
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        identityID = try container.decode(SSHIdentity.ID.self, forKey: .identityID)
        tmuxExecutablePath = try container.decodeIfPresent(String.self, forKey: .tmuxExecutablePath)
        usesTmuxConfig = try container.decodeIfPresent(Bool.self, forKey: .usesTmuxConfig) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(username, forKey: .username)
        try container.encode(identityID, forKey: .identityID)
        try container.encodeIfPresent(tmuxExecutablePath, forKey: .tmuxExecutablePath)
        try container.encode(usesTmuxConfig, forKey: .usesTmuxConfig)
    }
}

/// The multiplexer that hosts a saved session.
enum SessionBackend: String, Codable, Sendable {
    case tmux

    var displayName: String {
        switch self {
        case .tmux: "tmux"
        }
    }

    /// The name a new session starts with: none for tmux.
    var defaultSessionName: String {
        switch self {
        case .tmux: ""
        }
    }

    /// The oldest version VoiceMux runs. For tmux it's the oldest the terminal library's control-mode client
    /// accepts: it closes the session on anything older.
    var minimumSupportedVersion: String {
        switch self {
        case .tmux: "3.1"
        }
    }
}

/// Names a session on a server.
struct SessionLocator: Hashable, Sendable {
    let backend: SessionBackend
    let name: String
}

/// A session a backend's discovery listed on a server.
struct DiscoveredSession: Equatable, Sendable {
    let name: String
    /// Whether the session is running; tmux lists only running sessions.
    let isRunning: Bool
    /// How many windows the session has, when the backend's list says; nil when it doesn't.
    var windowCount: Int? = nil
}

/// What a backend's discovery found on a server: where its program is, and its sessions.
struct SessionListing: Equatable, Sendable {
    let executablePath: String
    let sessions: [DiscoveredSession]
}

struct SavedWorkspace: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let serverID: SavedServer.ID
    let backend: SessionBackend
    var sessionName: String
    var lastOpenedAt: Date

    init(
        id: UUID = UUID(),
        serverID: SavedServer.ID,
        backend: SessionBackend = .tmux,
        sessionName: String,
        lastOpenedAt: Date = Date()
    ) {
        self.id = id
        self.serverID = serverID
        self.backend = backend
        self.sessionName = sessionName
        self.lastOpenedAt = lastOpenedAt
    }

    /// A workspace saved on a backend VoiceMux no longer supports: loading drops it.
    struct RetiredBackendError: Error, Equatable {
        let backend: String
    }

    /// Backends VoiceMux once supported and has removed. Any other unknown backend fails the load.
    static let retiredBackends: Set<String> = ["herdr"]

    // Workspaces saved before backends existed have no backend and are tmux.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        serverID = try container.decode(SavedServer.ID.self, forKey: .serverID)
        let rawBackend = try container.decodeIfPresent(String.self, forKey: .backend) ?? SessionBackend.tmux.rawValue
        guard let backend = SessionBackend(rawValue: rawBackend) else {
            if Self.retiredBackends.contains(rawBackend) { throw RetiredBackendError(backend: rawBackend) }
            throw DecodingError.dataCorruptedError(
                forKey: .backend, in: container, debugDescription: "Unknown backend \(rawBackend)"
            )
        }
        self.backend = backend
        sessionName = try container.decode(String.self, forKey: .sessionName)
        lastOpenedAt = try container.decode(Date.self, forKey: .lastOpenedAt)
    }

    var locator: SessionLocator {
        SessionLocator(backend: backend, name: sessionName)
    }
}

/// How opening a session treats one that isn't there. VoiceMux creates a session only when asked: New Session and
/// Restart.
enum SessionOpening: Equatable, Sendable {
    /// Attach to the session by its exact name; a session that's gone stays gone.
    case attach
    /// Attach to it, or create it when it isn't there.
    case create
}

struct SessionTarget: Equatable, Sendable {
    let server: SavedServer
    let workspace: SavedWorkspace
    let sshAuth: ResolvedSSHAuth
    let terminalSettings: TerminalSettings
    var opening: SessionOpening

    var locator: SessionLocator {
        workspace.locator
    }

    init(
        server: SavedServer,
        workspace: SavedWorkspace,
        sshAuth: ResolvedSSHAuth,
        terminalSettings: TerminalSettings = .default,
        opening: SessionOpening = .attach
    ) {
        self.server = server
        self.workspace = workspace
        self.sshAuth = sshAuth
        self.terminalSettings = terminalSettings
        self.opening = opening
    }
}

struct SSHHostKeyTrustChallenge: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case unknown
        case changed
    }

    let kind: Kind
    let serverID: SavedServer.ID
    let host: String
    let trustedKeyType: String?
    let trustedOpenSSHPublicKey: String?
    let receivedKeyType: String
    let receivedOpenSSHPublicKey: String
    /// The server's SSH port, which names the host in the trust prompt when it isn't 22.
    var port: Int = 22
}

extension SSHHostKeyTrustChallenge {
    /// The host as the trust prompt names it: "example.com", or "example.com:2222" off the usual port.
    var displayHost: String {
        port == 22 ? host : "\(host):\(port)"
    }

    var receivedKeyFingerprint: String? {
        let parts = receivedOpenSSHPublicKey.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else {
            return nil
        }

        let digest = Data(SHA256.hash(data: blob))
        return "SHA256:\(digest.base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "=")))"
    }

    /// The key's type on a line of its own, then its fingerprint in lines of `width` characters, for an alert:
    /// left to wrap on its own, the one long word breaks with a hyphen that reads as part of the key. The type
    /// says which of the server's host keys to compare, as the repair panel's key does.
    var receivedKeyFingerprintLines: String? {
        receivedKeyFingerprint.map { "\(receivedKeyType)\n" + Self.lines($0, width: 25) }
    }

    static func lines(_ text: String, width: Int) -> String {
        stride(from: 0, to: text.count, by: width).map { start in
            let from = text.index(text.startIndex, offsetBy: start)
            return String(text[from..<(text.index(from, offsetBy: width, limitedBy: text.endIndex) ?? text.endIndex)])
        }.joined(separator: "\n")
    }
}

struct TerminalDisconnectReason: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case transportIO
        case serverUnreachable
        case authentication
        /// Tailscale asked to verify the connection, and it wasn't verified in time.
        case verificationExpired
        /// The session is gone from the server: it was ended or killed, or it never existed.
        case sessionEnded
        case hostKey
        case profile
        /// The session's program isn't installed on the server, or can't be run there.
        case backendUnavailable(SessionBackend)
        case remoteExit
        case runtime
        case userClosed
        case unknown

        var traceLabel: String {
            switch self {
            case .transportIO:
                "transport_io"
            case .serverUnreachable:
                "server_unreachable"
            case .authentication:
                "authentication"
            case .verificationExpired:
                "verification_expired"
            case .sessionEnded:
                "session_ended"
            case .hostKey:
                "host_key"
            case .profile:
                "profile"
            case .backendUnavailable(let backend):
                "\(backend.rawValue)_unavailable"
            case .remoteExit:
                "remote_exit"
            case .runtime:
                "runtime"
            case .userClosed:
                "user_closed"
            case .unknown:
                "unknown"
            }
        }
    }

    let kind: Kind
    /// What went wrong. The session's screen shows it for a backend problem or an exit, whose words come from
    /// where it happened; every other kind has the same words there each time, and this is for diagnostics.
    let message: String
    /// The server's own words, shown under `message`.
    let detail: String?
    /// What's wrong with the backend's program, for a backend that's unavailable.
    let backendProblem: BackendProblem?
    let hostKeyChallenge: SSHHostKeyTrustChallenge?
    /// The keepalive closed the connection after it went quiet and didn't answer a probe.
    let closedByKeepalive: Bool
    /// The check after a network path change closed the connection: it didn't answer.
    let closedForPathChange: Bool
    /// The server couldn't be reached while the phone had no usable network, so the network, not the server, is
    /// what to wait for.
    var isOffline: Bool

    init(
        kind: Kind,
        message: String,
        detail: String? = nil,
        backendProblem: BackendProblem? = nil,
        hostKeyChallenge: SSHHostKeyTrustChallenge? = nil,
        closedByKeepalive: Bool = false,
        closedForPathChange: Bool = false,
        isOffline: Bool = false
    ) {
        self.isOffline = isOffline
        self.kind = kind
        self.message = message
        self.detail = detail
        self.backendProblem = backendProblem
        self.hostKeyChallenge = hostKeyChallenge
        self.closedByKeepalive = closedByKeepalive
        self.closedForPathChange = closedForPathChange
    }

    var allowsAutomaticReconnect: Bool {
        switch kind {
        case .transportIO:
            true
        case .serverUnreachable, .authentication, .verificationExpired, .sessionEnded, .hostKey, .profile,
             .backendUnavailable, .remoteExit, .runtime, .userClosed, .unknown:
            false
        }
    }

    /// Whether returning to the foreground retries the session. A server unreachable while the app was
    /// suspended is usually only the network that was off then, so it gets this one retry too.
    var allowsForegroundReconnect: Bool {
        allowsAutomaticReconnect || kind == .serverUnreachable
    }

    /// A reconnect that stopped with a card (the server's key changed, its sign-in was refused, the session ended,
    /// to restart or close, or the server can't be reached, to try again): the last screen stays behind the card,
    /// so the user keeps their place, or sees what an ended session last showed, while they decide or wait.
    var keepsLastScreen: Bool { [.hostKey, .authentication, .sessionEnded, .serverUnreachable].contains(kind) }
}

enum TerminalReconnectSource: Equatable, Hashable, Sendable {
    case activeSessionTap
    case foreground
    case manualButton
    case transportLoss
    /// The connection went quiet and didn't answer the keepalive's probe, so it was closed as dead.
    case keepaliveTimeout
    /// The network path changed and the connection didn't answer the check that followed, so it was closed as dead.
    case pathChange
    /// Restart on an ended session: a new, empty one with its name.
    case restart
    /// The session on screen couldn't reach its server, and the timer tried again (`UnreachableRetryTimer`).
    case unreachableRetry

    /// The automatic reconnect after the session's own runtime lost its connection.
    static func afterRuntimeDisconnect(_ reason: TerminalDisconnectReason) -> TerminalReconnectSource {
        if reason.closedByKeepalive { return .keepaliveTimeout }
        if reason.closedForPathChange { return .pathChange }
        return .transportLoss
    }

    var isAutomatic: Bool {
        switch self {
        case .foreground, .transportLoss, .keepaliveTimeout, .pathChange, .unreachableRetry:
            true
        case .activeSessionTap, .manualButton, .restart:
            false
        }
    }

    var traceLabel: String {
        switch self {
        case .activeSessionTap: "active_session_tap"
        case .foreground: "foreground"
        case .manualButton: "manual_button"
        case .transportLoss: "transport_loss"
        case .keepaliveTimeout: "keepalive_timeout"
        case .pathChange: "path_change"
        case .restart: "restart"
        case .unreachableRetry: "unreachable_retry"
        }
    }
}

// Root-visible terminal state for library display and reconnect policy.
// TerminalReadinessProjector.runtimeState reports .connected only with a
// writable protocol attachment and a selected pane whose attached renderer
// has published its first frame.
enum TerminalRuntimeState: Equatable, Sendable {
    case connecting
    case reconnecting(TerminalReconnectSource)
    case connected
    case disconnected(TerminalDisconnectReason)

    var disconnectedReason: TerminalDisconnectReason? {
        if case .disconnected(let reason) = self { return reason }
        return nil
    }

    var traceLabel: String {
        switch self {
        case .connecting:
            "connecting"
        case .reconnecting(let source):
            "reconnecting_\(source.traceLabel)"
        case .connected:
            "connected"
        case .disconnected(let reason):
            "disconnected_\(reason.kind.traceLabel)"
        }
    }
}

enum TerminalRuntimeStateProjection {
    static func isRootVisibleConnected(_ state: TerminalRuntimeState) -> Bool {
        state == .connected
    }
}

enum TerminalRuntimeStateUpdateSource: Equatable, Sendable {
    case foreground
    case readiness
    case runtime

    var traceLabel: String {
        switch self {
        case .foreground:
            "foreground"
        case .readiness:
            "readiness"
        case .runtime:
            "runtime"
        }
    }
}

struct TerminalRuntimeStateUpdate: Equatable, Sendable {
    let workspaceID: SavedWorkspace.ID
    let instanceID: UUID
    let state: TerminalRuntimeState
    let source: TerminalRuntimeStateUpdateSource
}

struct TerminalRuntimeStateReportTracker: Equatable, Sendable {
    private var lastReportedState: TerminalRuntimeState?
    private var foregroundReportedDisconnectedState: TerminalRuntimeState?

    mutating func shouldReport(
        state: TerminalRuntimeState,
        source: TerminalRuntimeStateUpdateSource
    ) -> Bool {
        let stateChanged = lastReportedState != state
        let isForegroundDisconnect = source == .foreground && state.disconnectedReason != nil

        if stateChanged {
            lastReportedState = state
            foregroundReportedDisconnectedState = isForegroundDisconnect ? state : nil
            return true
        }

        guard isForegroundDisconnect,
              foregroundReportedDisconnectedState != state
        else {
            return false
        }

        foregroundReportedDisconnectedState = state
        return true
    }
}

struct TmuxConnectionDraft: Equatable, Sendable {
    let serverID: SavedServer.ID
    var displayName: String = ""
    var host: String = ""
    /// Empty until the user types one; the field shows 22 as its placeholder, and empty means 22.
    var port: String = ""
    var username: String = ""
    var tmuxExecutablePath: String = ""
    /// Whether the server's `@voicemux-*` tmux options apply to its sessions.
    var usesTmuxConfig = true
    var authenticationKind: SSHAuthenticationKind = .password
    var password: String = ""
    var secureEnclaveKey: SecureEnclaveSSHKey?
    var privateKeyPEM: String = ""
    var privateKeyFileName: String = ""
    var privateKeyPassphrase: String = ""
    var backend: SessionBackend = .tmux
    var sessionName: String = ""

    init(serverID: SavedServer.ID = UUID()) {
        self.serverID = serverID
    }

    static let defaultPort = 22

    /// The port the draft connects on: 22 while the field is empty, nil when it isn't a port.
    /// What a host field holds: a host name, an IPv4 or IPv6 address (bracketed, with a zone), never a space.
    static func isPlausibleHost(_ host: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:[]%"))
        return !host.isEmpty && host.unicodeScalars.allSatisfy(allowed.contains)
    }

    static let hostHint = "Enter a host name or IP address, such as example.com or 192.168.1.10."

    /// The host field as typed, without the spaces a host never has.
    static func hostInput(_ text: String) -> String {
        text.filter { !$0.isWhitespace }
    }

    /// The port field as typed, digits only.
    static func portInput(_ text: String) -> String {
        text.filter(\.isASCII).filter(\.isNumber)
    }

    var resolvedPort: Int? {
        let trimmed = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.defaultPort }
        guard let port = Int(trimmed), (1...65_535).contains(port) else { return nil }
        return port
    }

    init(server: SavedServer, workspace: SavedWorkspace) {
        self.init(serverID: server.id)
        self.displayName = server.displayName
        self.host = server.host
        self.port = server.port == Self.defaultPort ? "" : String(server.port)
        self.username = server.username
        self.tmuxExecutablePath = server.tmuxExecutablePath ?? ""
        self.usesTmuxConfig = server.usesTmuxConfig
        self.backend = workspace.backend
        self.sessionName = workspace.sessionName
    }

    init(
        server: SavedServer,
        workspace: SavedWorkspace,
        identity: SSHIdentity,
        credential: SSHCredential?
    ) {
        self.init(server: server, workspace: workspace)
        self.authenticationKind = identity.authenticationKind

        switch credential {
        case .some(.password(let password)):
            self.password = password
        case .some(.privateKey(let credential)):
            self.secureEnclaveKey = credential.secureEnclaveKey
            self.privateKeyPEM = credential.privateKeyPEM
            self.privateKeyPassphrase = credential.passphrase ?? ""
        case .none:
            break
        }
    }

    /// The private key the draft adds the server with: imported, pasted or made on this device.
    var privateKeyCredential: SSHPrivateKeyCredential {
        SSHPrivateKeyCredential(
            privateKeyPEM: privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines),
            passphrase: privateKeyPassphrase.isEmpty ? nil : privateKeyPassphrase,
            secureEnclaveKey: secureEnclaveKey
        )
    }

    /// Whether the server's last check of `backend`, made with `server`'s saved settings, is about what this
    /// draft names: the same account at the same address and the same executable path. The sign-in method
    /// doesn't change what is installed for the account, so it doesn't count.
    func checksSameExecutable(as server: SavedServer, for backend: SessionBackend) -> Bool {
        let draftPath = switch backend {
        case .tmux: tmuxExecutablePath
        }
        let path = draftPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.trimmingCharacters(in: .whitespacesAndNewlines) == server.host
            && resolvedPort == server.port
            && username.trimmingCharacters(in: .whitespacesAndNewlines) == server.username
            && (path.isEmpty ? nil : path) == server.executablePath(for: backend)
    }
}

struct TmuxConnectionDraftValidation: Equatable, Sendable {
    var displayName: String?
    var host: String?
    var port: String?
    var username: String?
    var tmuxExecutablePath: String?
    var password: String?
    var privateKey: String?
    var privateKeyPassphrase: String?
    var sessionName: String?

    static let empty = TmuxConnectionDraftValidation()

    var isValid: Bool {
        displayName == nil &&
            host == nil &&
            port == nil &&
            username == nil &&
            tmuxExecutablePath == nil &&
            password == nil &&
            privateKey == nil &&
            privateKeyPassphrase == nil &&
            sessionName == nil
    }
}

struct ValidatedTmuxConnectionDraft: Equatable, Sendable {
    let server: ValidatedTmuxServerDraft
    let workspace: SavedWorkspace
}

struct ValidatedTmuxServerDraft: Equatable, Sendable {
    enum Credential: Equatable, Sendable {
        case password(String)
        case privateKey(SSHPrivateKeyCredential)
        case none

        var authenticationKind: SSHAuthenticationKind {
            switch self {
            case .password:
                .password
            case .privateKey:
                .privateKey
            case .none:
                .none
            }
        }
    }

    let serverID: SavedServer.ID
    let displayName: String
    let host: String
    let port: Int
    let username: String
    let tmuxExecutablePath: String?
    var usesTmuxConfig = true
    let credential: Credential

    func savedServer(identityID: SSHIdentity.ID) -> SavedServer {
        SavedServer(
            id: serverID,
            displayName: displayName,
            host: host,
            port: port,
            username: username,
            identityID: identityID,
            tmuxExecutablePath: tmuxExecutablePath,
            usesTmuxConfig: usesTmuxConfig
        )
    }
}

struct ValidatedTmuxWorkspaceDraft: Equatable, Sendable {
    let workspace: SavedWorkspace
}

enum TmuxConnectionDraftValidationResult: Equatable, Sendable {
    case valid(ValidatedTmuxConnectionDraft)
    case invalid(TmuxConnectionDraftValidation)
}

enum TmuxServerDraftValidationResult: Equatable, Sendable {
    case valid(ValidatedTmuxServerDraft)
    case invalid(TmuxConnectionDraftValidation)
}

enum TmuxWorkspaceDraftValidationResult: Equatable, Sendable {
    case valid(ValidatedTmuxWorkspaceDraft)
    case invalid(TmuxConnectionDraftValidation)
}

enum TmuxConnectionDraftValidator {
    static func validate(
        _ draft: TmuxConnectionDraft,
        existingServerID: SavedServer.ID?,
        existingWorkspaceID: SavedWorkspace.ID?
    ) -> TmuxConnectionDraftValidationResult {
        let serverResult = validateServer(draft, existingServerID: existingServerID)
        let workspaceServerID: SavedServer.ID
        if case .valid(let serverSubmission) = serverResult {
            workspaceServerID = serverSubmission.serverID
        } else {
            workspaceServerID = existingServerID ?? UUID()
        }

        let workspaceResult = validateWorkspace(
            draft,
            serverID: workspaceServerID,
            existingWorkspaceID: existingWorkspaceID
        )

        if case .valid(let serverSubmission) = serverResult,
           case .valid(let workspaceSubmission) = workspaceResult {
            return .valid(
                ValidatedTmuxConnectionDraft(
                    server: serverSubmission,
                    workspace: workspaceSubmission.workspace
                )
            )
        }

        var validation = TmuxConnectionDraftValidation.empty
        if case .invalid(let serverValidation) = serverResult {
            validation.merge(serverValidation)
        }
        if case .invalid(let workspaceValidation) = workspaceResult {
            validation.merge(workspaceValidation)
        }
        return .invalid(validation)
    }

    /// Why an executable path can't be used, or nil when it is empty (automatic) or usable.
    static func executablePathProblem(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.hasPrefix("/") {
            return "Enter an absolute path beginning with /."
        }
        if trimmed.contains("\n") || trimmed.contains("\r") || trimmed.contains("\0") {
            return "Executable path contains invalid characters."
        }
        return nil
    }

    /// One line under a server form whose Add or Save is disabled, saying what it still needs ("Enter a host
    /// and a user."), then any other problem in the field's own words. The fields' own messages show only once
    /// the form is submitted, which a disabled button never does. Nil when the form can be submitted.
    static func serverSubmitHint(_ draft: TmuxConnectionDraft) -> String? {
        guard case .invalid(let validation) = validateServer(draft, existingServerID: nil) else { return nil }
        let key = draft.privateKeyCredential
        let keyIsMissing = key.privateKeyPEM.isEmpty && key.secureEnclaveKey == nil
        let needed = [
            validation.displayName.map { _ in "a name" },
            draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "a host" : nil,
            validation.username.map { _ in "a user" },
            validation.password.map { _ in "a password" },
            keyIsMissing ? validation.privateKey.map { _ in "a private key" } : nil,
            validation.privateKeyPassphrase.map { _ in "the key's passphrase" },
        ].compactMap { $0 }
        let problems = [
            draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : validation.host,
            validation.port,
            keyIsMissing ? nil : validation.privateKey,
            validation.tmuxExecutablePath,
        ].compactMap { $0 }
        let lines = (needed.isEmpty ? [] : ["Enter \(listed(needed))."]) + problems
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// "a", "a and b", "a, b and c".
    private static func listed(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    static func validateServer(
        _ draft: TmuxConnectionDraft,
        existingServerID: SavedServer.ID?
    ) -> TmuxServerDraftValidationResult {
        var validation = TmuxConnectionDraftValidation.empty
        let displayName = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTmuxExecutablePath = draft.tmuxExecutablePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tmuxExecutablePath = trimmedTmuxExecutablePath.isEmpty
            ? nil
            : trimmedTmuxExecutablePath
        let password = draft.password
        let privateKey = draft.privateKeyCredential

        if displayName.isEmpty {
            validation.displayName = "Name is required."
        }

        if host.isEmpty {
            validation.host = "IP or hostname is required."
        } else if !TmuxConnectionDraft.isPlausibleHost(host) {
            validation.host = TmuxConnectionDraft.hostHint
        }

        // The rest is checked too, so the form says everything that's missing, not only the port.
        let port = draft.resolvedPort
        if port == nil {
            validation.port = "Port must be a number from 1 to 65535."
        }

        let serverID = existingServerID ?? draft.serverID
        if username.isEmpty {
            validation.username = "Username is required."
        }

        validation.tmuxExecutablePath = executablePathProblem(draft.tmuxExecutablePath)

        let credential: ValidatedTmuxServerDraft.Credential
        switch draft.authenticationKind {
        case .password:
            if password.isEmpty {
                validation.password = "Password is required."
            }
            credential = .password(password)

        case .privateKey:
            if privateKey.privateKeyPEM.isEmpty && privateKey.secureEnclaveKey == nil {
                validation.privateKey = "Private key is required."
            } else {
                do {
                    let inspection = try privateKey.inspect()
                    if inspection.isEncrypted && privateKey.passphrase == nil {
                        validation.privateKeyPassphrase = "Passphrase is required for encrypted private keys."
                    }
                } catch {
                    if let error = error as? LocalizedError {
                        validation.privateKey = error.errorDescription ?? "Private key could not be read."
                    } else {
                        validation.privateKey = "Private key could not be read."
                    }
                }
            }
            credential = .privateKey(privateKey)

        case .none:
            credential = .none
        }

        guard validation.isValid, let port else {
            return .invalid(validation)
        }

        return .valid(
            ValidatedTmuxServerDraft(
                serverID: serverID,
                displayName: displayName,
                host: host,
                port: port,
                username: username,
                tmuxExecutablePath: tmuxExecutablePath,
                usesTmuxConfig: draft.usesTmuxConfig,
                credential: credential
            )
        )
    }

    static func validateWorkspace(
        _ draft: TmuxConnectionDraft,
        serverID: SavedServer.ID,
        existingWorkspaceID: SavedWorkspace.ID?
    ) -> TmuxWorkspaceDraftValidationResult {
        var validation = TmuxConnectionDraftValidation.empty
        let sessionName = draft.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)

        let savedName: String
        switch draft.backend {
        case .tmux:
            if sessionName.isEmpty {
                validation.sessionName = "tmux session name is required."
            }
            savedName = TmuxSessionName.kept(sessionName)
        }

        guard validation.isValid else {
            return .invalid(validation)
        }

        return .valid(
            ValidatedTmuxWorkspaceDraft(
                workspace: SavedWorkspace(
                    id: existingWorkspaceID ?? UUID(),
                    serverID: serverID,
                    backend: draft.backend,
                    sessionName: savedName,
                    lastOpenedAt: Date()
                )
            )
        )
    }
}

/// A session's name as tmux keeps it: tmux turns ':' and '.' into '_' when it names a session, so `work.api` is
/// `work_api` on the server, and attaching by `work.api` would look for pane `api`.
enum TmuxSessionName {
    static func kept(_ name: String) -> String {
        String(name.map { $0 == ":" || $0 == "." ? "_" : $0 })
    }
}

private extension TmuxConnectionDraftValidation {
    mutating func merge(_ other: TmuxConnectionDraftValidation) {
        displayName = displayName ?? other.displayName
        host = host ?? other.host
        port = port ?? other.port
        username = username ?? other.username
        tmuxExecutablePath = tmuxExecutablePath ?? other.tmuxExecutablePath
        password = password ?? other.password
        privateKey = privateKey ?? other.privateKey
        privateKeyPassphrase = privateKeyPassphrase ?? other.privateKeyPassphrase
        sessionName = sessionName ?? other.sessionName
    }
}
