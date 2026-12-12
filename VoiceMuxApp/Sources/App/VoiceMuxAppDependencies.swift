@preconcurrency import Citadel
import Foundation
import NIOCore
import UIKit

enum VoiceMuxConnectionTimeouts {
    static let terminalSSHConnect: TimeAmount = .seconds(10)
    static let tailscaleSSHAuthentication: TimeAmount = .minutes(5)
    static let publicKeyInstallSSHConnect: TimeAmount = .seconds(10)
    static let tmuxControlNoResponse: TimeAmount = .seconds(15)
    static let sftpSSHConnect: TimeAmount = .seconds(15)
    static let sftpOperation: TimeAmount = .seconds(15)
}

enum SSHAccessVerificationError: Error, Equatable, LocalizedError {
    case commandFailed(status: Int)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let status):
            "The server accepted the login but couldn't run a command (exit status \(status))."
        }
    }
}

struct VoiceMuxAppDependencies: Sendable {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
    /// The UI-test settings (`VOICEMUX_UI_TEST_AGENT_*`) the root model's agent reads: the app's process environment,
    /// or a test's own.
    var agentTestEnvironment = VoiceMuxProcessEnvironment.current
#endif
    /// Where drafts (`ComposerDraftStore`) and agent conversations (`AgentHistoryStore`) are kept; nil keeps none.
    var composerDraftStore: ComposerDraftStore?, agentHistory: AgentHistoryStore?

    private struct TailscaleSSHCheckConfiguration {
        let authenticationTimeout: TimeAmount
        let onEvent: (@Sendable (TailscaleSSHCheckEvent) -> Void)?
    }

    let profileRepository: any ConnectionProfileRepository
    let settingsRepository: any TerminalSettingsRepository
    let shortcutRepository: any ShortcutRepository
    let credentialStore: any SSHCredentialStore
    let trustedHostStore: TrustedHostStore
    /// Each server's last-read `@voicemux-*` tmux options.
    let tmuxConfigCache: any TmuxConfigCacheStore
    /// The multipane zoom a session gets when neither this device nor the server's tmux options set it.
    let defaultZoomMultipaneWindows: Bool
    let publicKeyInstaller: SSHPublicKeyInstaller
    /// Where the agent's configuration and app secret are kept.
    let agentCredentialStore: any AgentCredentialStore
    /// Makes the transport for one agent conversation with a configuration.
    let agentTransportFactory: @MainActor @Sendable (AgentConfiguration) -> any AgentTransport
    /// Asks for the microphone before a voice conversation starts.
    let agentMicrophonePermission: any AgentMicrophonePermission
    private let sshRootService: VoiceMuxSSHRootService
    /// The SFTP sessions previews and attachments share, one per server transfer connection.
    private let sftpSessions: VoiceMuxTransferSFTPSessions
    private let transportFactory: @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService
    ) -> any TmuxControlTransport
    private let sshConnectionPrewarmer: @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService
    ) async -> Void
    private let sshConnectionChecker: @Sendable (
        _ reason: String,
        _ sshRootService: VoiceMuxSSHRootService
    ) async -> Void
    private let attachmentTransferServiceFactory: @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService
    ) -> any GhosttyAttachmentTransferService
    private let terminalPreviewClientFactory: @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService
    ) -> TerminalPreviewClient?
    private let serverFileReader: ServerFileReader
    private let tmuxSessionDiscoverer: @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService
    ) async throws -> SessionListing
    private let sshAccessVerifier: @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService
    ) async throws -> Void
    private let debugConnectionSeeder: @Sendable (
        _ profileRepository: any ConnectionProfileRepository,
        _ credentialStore: any SSHCredentialStore
    ) async throws -> Bool
    private let shellHistoryReader: ShellHistoryReader
    private let tmuxVersionReader: TmuxVersionReader
    private let sshCommandRunner: SSHCommandRunner

    /// Runs one command on a server, with `stdin`, and returns its exit status and output.
    typealias SSHCommandRunner = @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService,
        _ command: String,
        _ stdin: Data?
    ) async throws -> VoiceMuxSSHExecResult

    /// The version `executable -V` reports on the target's server, or nil when it says nothing VoiceMux reads.
    typealias TmuxVersionReader = @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService,
        _ executable: String
    ) async throws -> String?

    /// Reads a shell's history file on a server.
    typealias ShellHistoryReader = @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService,
        _ shell: ShellHistoryShell,
        _ limit: Int
    ) async throws -> ShellHistory

    init(
        profileRepository: any ConnectionProfileRepository,
        settingsRepository: any TerminalSettingsRepository,
        shortcutRepository: any ShortcutRepository,
        credentialStore: any SSHCredentialStore,
        trustedHostStore: TrustedHostStore,
        publicKeyInstaller: SSHPublicKeyInstaller,
        sshRootService: VoiceMuxSSHRootService = VoiceMuxSSHRootService(),
        sftpSessions: VoiceMuxTransferSFTPSessions = VoiceMuxTransferSFTPSessions(),
        transportFactory: @escaping @Sendable (
            _ target: SessionTarget,
            _ trustedHostStore: TrustedHostStore,
            _ sshRootService: VoiceMuxSSHRootService
        ) -> any TmuxControlTransport = VoiceMuxAppDependencies.liveTransport,
        sshConnectionPrewarmer: @escaping @Sendable (
            _ target: SessionTarget,
            _ trustedHostStore: TrustedHostStore,
            _ sshRootService: VoiceMuxSSHRootService
        ) async -> Void = VoiceMuxAppDependencies.liveSSHConnectionPrewarmer,
        sshConnectionChecker: @escaping @Sendable (
            _ reason: String,
            _ sshRootService: VoiceMuxSSHRootService
        ) async -> Void = { reason, sshRootService in sshRootService.checkConnections(reason: reason) },
        // nil: the live service, on `sftpSessions`.
        attachmentTransferServiceFactory: (@Sendable (
            _ target: SessionTarget,
            _ trustedHostStore: TrustedHostStore,
            _ sshRootService: VoiceMuxSSHRootService
        ) -> any GhosttyAttachmentTransferService)? = nil,
        // nil: the live client, on `sftpSessions`.
        terminalPreviewClientFactory: (@Sendable (
            _ target: SessionTarget,
            _ trustedHostStore: TrustedHostStore,
            _ sshRootService: VoiceMuxSSHRootService
        ) -> TerminalPreviewClient?)? = nil,
        // nil: read over SFTP, on `sftpSessions`.
        serverFileReader: ServerFileReader? = nil,
        tmuxSessionDiscoverer: @escaping @Sendable (
            _ target: SessionTarget,
            _ trustedHostStore: TrustedHostStore,
            _ sshRootService: VoiceMuxSSHRootService
        ) async throws -> SessionListing = VoiceMuxAppDependencies.liveTmuxSessionDiscoverer,
        sshAccessVerifier: @escaping @Sendable (
            _ target: SessionTarget,
            _ trustedHostStore: TrustedHostStore,
            _ sshRootService: VoiceMuxSSHRootService
        ) async throws -> Void = VoiceMuxAppDependencies.liveSSHAccessVerifier,
        debugConnectionSeeder: @escaping @Sendable (
            _ profileRepository: any ConnectionProfileRepository,
            _ credentialStore: any SSHCredentialStore
        ) async throws -> Bool = VoiceMuxAppDependencies.liveDebugConnectionSeeder,
        shellHistoryReader: @escaping ShellHistoryReader = VoiceMuxAppDependencies.liveShellHistoryReader,
        tmuxVersionReader: @escaping TmuxVersionReader = VoiceMuxAppDependencies.liveTmuxVersionReader,
        sshCommandRunner: @escaping SSHCommandRunner = VoiceMuxAppDependencies.liveSSHCommandRunner,
        tmuxConfigCache: any TmuxConfigCacheStore = InMemoryTmuxConfigCacheStore(),
        defaultZoomMultipaneWindows: Bool = false,
        agentCredentialStore: any AgentCredentialStore,
        agentTransportFactory: @escaping @MainActor @Sendable (AgentConfiguration) -> any AgentTransport,
        agentMicrophonePermission: any AgentMicrophonePermission = LiveAgentMicrophonePermission()
    ) {
        self.profileRepository = profileRepository
        self.settingsRepository = settingsRepository
        self.shortcutRepository = shortcutRepository
        self.credentialStore = credentialStore
        self.trustedHostStore = trustedHostStore
        self.publicKeyInstaller = publicKeyInstaller
        self.sshRootService = sshRootService
        self.sftpSessions = sftpSessions
        self.transportFactory = transportFactory
        self.sshConnectionPrewarmer = sshConnectionPrewarmer
        self.sshConnectionChecker = sshConnectionChecker
        self.attachmentTransferServiceFactory = attachmentTransferServiceFactory ?? { target, trustedHostStore, sshRootService in
            Self.liveAttachmentTransferService(
                target: target,
                trustedHostStore: trustedHostStore,
                sshRootService: sshRootService,
                sftpSessions: sftpSessions
            )
        }
        self.terminalPreviewClientFactory = terminalPreviewClientFactory ?? { target, trustedHostStore, sshRootService in
            Self.liveTerminalPreviewClient(
                target: target,
                trustedHostStore: trustedHostStore,
                sshRootService: sshRootService,
                sftpSessions: sftpSessions
            )
        }
        self.serverFileReader = serverFileReader ?? { target, trustedHostStore, sshRootService, path, maximumByteCount in
            try await Self.liveServerFileReader(
                target: target,
                trustedHostStore: trustedHostStore,
                sshRootService: sshRootService,
                sftpSessions: sftpSessions,
                path: path,
                maximumByteCount: maximumByteCount
            )
        }
        self.tmuxSessionDiscoverer = tmuxSessionDiscoverer
        self.sshAccessVerifier = sshAccessVerifier
        self.debugConnectionSeeder = debugConnectionSeeder
        self.shellHistoryReader = shellHistoryReader
        self.tmuxVersionReader = tmuxVersionReader
        self.sshCommandRunner = sshCommandRunner
        self.tmuxConfigCache = tmuxConfigCache
        self.defaultZoomMultipaneWindows = defaultZoomMultipaneWindows
        self.agentCredentialStore = agentCredentialStore
        self.agentTransportFactory = agentTransportFactory
        self.agentMicrophonePermission = agentMicrophonePermission
    }

    @MainActor
    static func launch() -> Result<VoiceMuxAppDependencies, Error> {
        Result {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
            if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" {
                return try uiTesting()
            }
#endif
            return try live()
        }
    }

    @MainActor
    static func live() throws -> VoiceMuxAppDependencies {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        let environment = VoiceMuxProcessEnvironment.current
        let usesEphemeralDebugStorage = environment[DebugLiveEnvironmentKey.ephemeralStorage] == "1"
        let root: URL
        let credentialStore: any SSHCredentialStore
        if usesEphemeralDebugStorage {
            root = try ApplicationStorage.voicemuxRoot(
                overridePath: FileManager.default.temporaryDirectory
                    .appendingPathComponent("VoiceMuxLiveDebug-\(UUID().uuidString)", isDirectory: true)
                    .path
            )
            credentialStore = InMemorySSHCredentialStore()
        } else {
            root = try ApplicationStorage.voicemuxRoot()
            credentialStore = KeychainSSHCredentialStore()
        }
#else
        let root = try ApplicationStorage.voicemuxRoot()
        let credentialStore: any SSHCredentialStore = KeychainSSHCredentialStore()
#endif
        let agentCredentialStore: any AgentCredentialStore
        let agentTransportFactory: @MainActor @Sendable (AgentConfiguration) -> any AgentTransport
        let agentMicrophonePermission: any AgentMicrophonePermission
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if let scripted = uiTestingScriptedAgent() {
            (agentCredentialStore, agentTransportFactory) = scripted
        } else {
            // The opt-in live end-to-end tests keep the agent's credentials in memory only.
            let environment = VoiceMuxProcessEnvironment.current
            if let live = LiveAgentConfiguration.credentialStore(environment: environment) {
                agentCredentialStore = live
            } else if environment["VOICEMUX_UI_TESTING"] == "1",
                      environment["VOICEMUX_UI_TEST_AGENT_STORE"] == "memory" {
                // A UI test that saves an agent, as the Voice setup step does, keeps it out of the keychain, where
                // later tests would find it.
                agentCredentialStore = InMemoryAgentCredentialStore()
            } else {
#if DEBUG
                agentCredentialStore = DevAgentSeededCredentialStore.wrap(KeychainAgentCredentialStore(), environment: environment)
#else
                agentCredentialStore = KeychainAgentCredentialStore()
#endif
            }
            agentTransportFactory = liveAgentTransportFactory(credentials: agentCredentialStore)
        }
        agentMicrophonePermission = uiTestingMicrophonePermission() ?? LiveAgentMicrophonePermission()
#else
        agentCredentialStore = KeychainAgentCredentialStore()
        agentTransportFactory = liveAgentTransportFactory(credentials: agentCredentialStore)
        agentMicrophonePermission = LiveAgentMicrophonePermission()
#endif
        let trustedHostStore = TrustedHostStore(rootURL: root)
        var dependencies = VoiceMuxAppDependencies(
            profileRepository: FileBackedConnectionProfileRepository(rootURL: root),
            settingsRepository: FileBackedTerminalSettingsRepository(
                rootURL: root,
                defaultZoomMultipaneWindows: deviceDefaultZoomMultipaneWindows
            ),
            shortcutRepository: FileBackedShortcutRepository(rootURL: root),
            credentialStore: credentialStore,
            trustedHostStore: trustedHostStore,
            publicKeyInstaller: try SSHPublicKeyInstaller(
                trustedHostStore: trustedHostStore
            ),
            tmuxConfigCache: FileBackedTmuxConfigCacheStore(rootURL: root),
            defaultZoomMultipaneWindows: deviceDefaultZoomMultipaneWindows,
            agentCredentialStore: agentCredentialStore,
            agentTransportFactory: agentTransportFactory,
            agentMicrophonePermission: agentMicrophonePermission
        )
        (dependencies.composerDraftStore, dependencies.agentHistory) = (.shared, .shared)
        return dependencies
    }

    private static func liveAgentTransportFactory(
        credentials: any AgentCredentialStore
    ) -> @MainActor @Sendable (AgentConfiguration) -> any AgentTransport {
        { configuration in
            ElevenLabsAgentTransport(
                configuration: configuration,
                credentials: credentials,
                tokenProvider: AgentTokenProvider()
            )
        }
    }

    @MainActor
    private static var deviceDefaultZoomMultipaneWindows: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Applies the user's host-key policy. Enabling registers legacy `ssh-rsa`
    /// host-key support process-wide (see `VoiceMuxSSHAlgorithmRegistration`).
    /// NIOSSH keeps a registration for the life of the process, so disabling
    /// takes effect at the next launch.
    func applyHostKeyPolicy(allowInsecureRSA: Bool) {
        if allowInsecureRSA {
            VoiceMuxSSHAlgorithmRegistration.ensureRegistered()
        }
    }

    func makeTransport(for target: SessionTarget) -> any TmuxControlTransport {
        transportFactory(target, trustedHostStore, sshRootService)
    }

    var tailscaleSSHCheckEvents: AsyncStream<TailscaleSSHCheckEvent> {
        sshRootService.tailscaleSSHCheckChallengeBroker.events
    }

    func prewarmSSHConnection(for target: SessionTarget) async {
        await sshConnectionPrewarmer(target, trustedHostStore, sshRootService)
    }

    /// Checks that every open server connection still answers, closing the dead ones so their sessions reconnect.
    func checkSSHConnections(reason: String) async {
        await sshConnectionChecker(reason, sshRootService)
    }

    func makeAttachmentTransferService(for target: SessionTarget) -> any GhosttyAttachmentTransferService {
        attachmentTransferServiceFactory(target, trustedHostStore, sshRootService)
    }

    /// Previews of the target server's files and local web pages, whichever backend its session runs.
    func makeTerminalPreviewClient(for target: SessionTarget) -> TerminalPreviewClient? {
        terminalPreviewClientFactory(target, trustedHostStore, sshRootService)
    }

    typealias ServerFileReader = @Sendable (
        _ target: SessionTarget,
        _ trustedHostStore: TrustedHostStore,
        _ sshRootService: VoiceMuxSSHRootService,
        _ path: String,
        _ maximumByteCount: UInt64
    ) async throws -> Data

    /// A small file on the target server, read whole over SFTP; refused past `maximumByteCount`.
    func readServerFile(for target: SessionTarget, path: String, maximumByteCount: UInt64) async throws -> Data {
        try await serverFileReader(target, trustedHostStore, sshRootService, path, maximumByteCount)
    }

    func discoverTmuxSessions(for target: SessionTarget) async throws -> SessionListing {
        try await tmuxSessionDiscoverer(target, trustedHostStore, sshRootService)
    }

    /// Checks that VoiceMux can sign in to the server and run a command, without
    /// requiring tmux or any other multiplexer there.
    func verifySSHAccess(for target: SessionTarget) async throws {
        try await sshAccessVerifier(target, trustedHostStore, sshRootService)
    }

    /// The last `limit` commands of `shell`'s history on the target's server, newest first.
    func readShellHistory(for target: SessionTarget, shell: ShellHistoryShell, limit: Int) async throws -> ShellHistory {
        try await shellHistoryReader(target, trustedHostStore, sshRootService, shell, limit)
    }

    /// The tmux version `executable -V` reports on the target's server.
    func readTmuxVersion(for target: SessionTarget, executable: String) async throws -> String? {
        try await tmuxVersionReader(target, trustedHostStore, sshRootService, executable)
    }

    /// Runs `command` on the target's server over SSH, sending `stdin`.
    func runSSHCommand(for target: SessionTarget, command: String, stdin: Data?) async throws -> VoiceMuxSSHExecResult {
        try await sshCommandRunner(target, trustedHostStore, sshRootService, command, stdin)
    }

    func closeIdleSSHConnections(forServerID serverID: SavedServer.ID) {
        Task { [sftpSessions, sshRootService] in
            // An open SFTP session holds its connection, so it closes first.
            await sftpSessions.closeIdleSessions { $0.serverID == serverID }
            await sshRootService.closeIdleConnections(forServerID: serverID)
        }
    }

    private static func liveTransport(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService
    ) -> any TmuxControlTransport {
        SSHTmuxControlTransport(
            configuration: sshConfiguration(
                for: target,
                trustedHostStore: trustedHostStore,
                tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker,
                traceFlowID: "session.open.\(target.workspace.id.uuidString)"
            ),
            sshRootService: sshRootService
        )
    }

    private static func liveSSHConnectionPrewarmer(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService
    ) async {
        guard target.sshAuth.credential != .none else {
            return
        }

        let trace = VoiceMuxTransportStartupTrace(flowID: nil)
        let configuration = sshConfiguration(
            for: target,
            trustedHostStore: trustedHostStore,
            tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker,
            traceFlowID: nil
        )
        guard let rootKey = configuration.sshRootKey else { return }

        await sshRootService.prewarmConnection(
            for: rootKey,
            configuration: configuration.sshRootConfiguration,
            trace: trace,
            reason: "library"
        )
    }

    static func sshConfiguration(
        for target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        tailscaleSSHCheckChallengeBroker: TailscaleSSHCheckChallengeBroker? = nil,
        traceFlowID: String?
    ) -> SSHTmuxControlConfiguration {
        let tailscaleSSHCheck = tailscaleSSHCheckConfiguration(
            credential: target.sshAuth.credential,
            broker: tailscaleSSHCheckChallengeBroker
        )
        return SSHTmuxControlConfiguration(
            host: target.server.host,
            port: target.server.port,
            authenticationMethod: {
                try SSHAuthenticationMethodFactory.make(
                    username: target.sshAuth.username,
                    credential: target.sshAuth.credential
                )
            },
            hostKeyValidator: trustedHostStore.validator(for: target.server),
            connectTimeout: VoiceMuxConnectionTimeouts.terminalSSHConnect,
            authenticationTimeout: tailscaleSSHCheck?.authenticationTimeout,
            onTailscaleSSHCheck: tailscaleSSHCheck?.onEvent,
            controlNoResponseTimeout: VoiceMuxConnectionTimeouts.tmuxControlNoResponse,
            tmuxExecutable: target.server.tmuxExecutablePath ?? "tmux",
            sessionName: target.workspace.sessionName,
            sessionOpening: target.opening,
            traceFlowID: traceFlowID,
            sshRootKey: VoiceMuxSSHRootKey(target: target, purpose: .interactive)
        )
    }

    /// The SSH root for moving a server's files and page traffic, which allows a slower connect than a
    /// terminal's.
    static func transferSSHRootConfiguration(
        for target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        tailscaleSSHCheckChallengeBroker: TailscaleSSHCheckChallengeBroker? = nil
    ) -> VoiceMuxSSHRootConfiguration {
        sshRootConfiguration(
            for: target,
            trustedHostStore: trustedHostStore,
            tailscaleSSHCheckChallengeBroker: tailscaleSSHCheckChallengeBroker,
            connectTimeout: VoiceMuxConnectionTimeouts.sftpSSHConnect
        )
    }

    private static func liveAttachmentTransferService(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        sftpSessions: VoiceMuxTransferSFTPSessions
    ) -> any GhosttyAttachmentTransferService {
        let rootConfiguration = transferSSHRootConfiguration(
            for: target,
            trustedHostStore: trustedHostStore,
            tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker
        )
        let provider = VoiceMuxCitadelSFTPClientProvider(
            sshRootService: sshRootService,
            sessions: sftpSessions,
            rootKey: VoiceMuxSSHRootKey(target: target, purpose: .transfer),
            rootConfiguration: rootConfiguration,
            operationTimeout: VoiceMuxConnectionTimeouts.sftpOperation
        )
        return GhosttyAttachmentSFTPClientProviderTransferService(provider: provider)
    }

    /// Previews share the server's transfer connection and its SFTP session with attachments: a file while it
    /// downloads, a page while it is open. Terminal traffic stays on the interactive connection.
    private static func liveTerminalPreviewClient(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        sftpSessions: VoiceMuxTransferSFTPSessions
    ) -> TerminalPreviewClient? {
        let rootKey = VoiceMuxSSHRootKey(target: target, purpose: .transfer)
        let rootConfiguration = transferSSHRootConfiguration(
            for: target,
            trustedHostStore: trustedHostStore,
            tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker
        )
        return TerminalPreviewClient(
            sftpProvider: VoiceMuxCitadelSFTPClientProvider(
                sshRootService: sshRootService,
                sessions: sftpSessions,
                rootKey: rootKey,
                rootConfiguration: rootConfiguration,
                operationTimeout: VoiceMuxConnectionTimeouts.sftpOperation
            ),
            liveForwardProvider: VoiceMuxPooledLiveForwardProvider(
                sshRootService: sshRootService,
                rootKey: rootKey,
                rootConfiguration: rootConfiguration
            )
        )
    }

    /// On the server's transfer connection, like previews, so terminal traffic stays on the interactive one.
    private static func liveServerFileReader(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        sftpSessions: VoiceMuxTransferSFTPSessions,
        path: String,
        maximumByteCount: UInt64
    ) async throws -> Data {
        let rootConfiguration = transferSSHRootConfiguration(
            for: target,
            trustedHostStore: trustedHostStore,
            tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker
        )
        let provider = VoiceMuxCitadelSFTPClientProvider(
            sshRootService: sshRootService,
            sessions: sftpSessions,
            rootKey: VoiceMuxSSHRootKey(target: target, purpose: .transfer),
            rootConfiguration: rootConfiguration,
            operationTimeout: VoiceMuxConnectionTimeouts.sftpOperation
        )
        let loader = TerminalPreviewFileLoader(provider: provider, maximumByteCount: maximumByteCount)
        // The resource removes its local copy when it goes.
        let resource = try await loader.load(remotePath: path)
        return try Data(contentsOf: resource.url)
    }

    private static func liveTmuxSessionDiscoverer(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService
    ) async throws -> SessionListing {
        try await withClaimedSSHRoot(
            for: target,
            trustedHostStore: trustedHostStore,
            sshRootService: sshRootService
        ) { claimedRoot, configuration, trace in
            try await TmuxSessionDiscovery.discover(
                using: claimedRoot,
                tmuxExecutable: configuration.tmuxExecutable,
                trace: trace
            )
        }
    }

    private static func liveSSHAccessVerifier(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService
    ) async throws {
        try await withClaimedSSHRoot(
            for: target,
            trustedHostStore: trustedHostStore,
            sshRootService: sshRootService
        ) { claimedRoot, _, trace in
            let result = try await VoiceMuxSSHExecSession.run(
                using: claimedRoot,
                command: "exit 0",
                stdin: nil,
                trace: trace
            )
            guard result.exitStatus == 0 else {
                throw SSHAccessVerificationError.commandFailed(status: result.exitStatus)
            }
        }
    }

    private static func liveSSHCommandRunner(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        command: String,
        stdin: Data?
    ) async throws -> VoiceMuxSSHExecResult {
        try await withClaimedSSHRoot(
            for: target,
            trustedHostStore: trustedHostStore,
            sshRootService: sshRootService
        ) { claimedRoot, _, trace in
            try await VoiceMuxSSHExecSession.run(using: claimedRoot, command: command, stdin: stdin, trace: trace)
        }
    }

    private static func liveShellHistoryReader(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        shell: ShellHistoryShell,
        limit: Int
    ) async throws -> ShellHistory {
        try await withClaimedSSHRoot(
            for: target,
            trustedHostStore: trustedHostStore,
            sshRootService: sshRootService
        ) { claimedRoot, _, trace in
            try await ShellHistory.read(shell: shell, limit: limit, using: claimedRoot, trace: trace)
        }
    }

    private static func liveTmuxVersionReader(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        executable: String
    ) async throws -> String? {
        try await withClaimedSSHRoot(
            for: target,
            trustedHostStore: trustedHostStore,
            sshRootService: sshRootService
        ) { claimedRoot, _, trace in
            let result = try await VoiceMuxSSHExecSession.run(
                using: claimedRoot, command: TmuxVersion.command(executable: executable), stdin: nil, trace: trace
            )
            guard result.exitStatus == 0 else { return nil }
            return TmuxVersion.parse(String(decoding: result.stdout, as: UTF8.self))
        }
    }

    /// Connects, verifies the host key and authenticates through a prepared
    /// SSH root, runs `operation` on the claimed root, then releases it.
    private static func withClaimedSSHRoot<Result>(
        for target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        sshRootService: VoiceMuxSSHRootService,
        operation: (
            VoiceMuxSSHClaimedRoot,
            SSHTmuxControlConfiguration,
            VoiceMuxTransportStartupTrace
        ) async throws -> Result
    ) async throws -> Result {
        let trace = VoiceMuxTransportStartupTrace(
            flowID: "session.discovery.\(target.server.id.uuidString)"
        )
        let configuration = sshConfiguration(
            for: target,
            trustedHostStore: trustedHostStore,
            tailscaleSSHCheckChallengeBroker: sshRootService.tailscaleSSHCheckChallengeBroker,
            traceFlowID: nil
        )
        guard let rootKey = configuration.sshRootKey else {
            preconditionFailure("Server exec requires an SSH root key")
        }

        let preparedRoot = await sshRootService.preparedRoot(
            for: rootKey,
            configuration: configuration.sshRootConfiguration,
            trace: trace
        )
        do {
            let sshRoot = try await preparedRoot.sshRoot()
            let claimedRoot = try await preparedRoot.claim(sshRoot, consumer: .exec, trace: trace)
            let result = try await operation(claimedRoot, configuration, trace)
            await preparedRoot.cancelAndCleanup()
            return result
        } catch {
            await preparedRoot.cancelAndCleanup()
            throw error
        }
    }

    private static func sshRootConfiguration(
        for target: SessionTarget,
        trustedHostStore: TrustedHostStore,
        tailscaleSSHCheckChallengeBroker: TailscaleSSHCheckChallengeBroker?,
        connectTimeout: TimeAmount
    ) -> VoiceMuxSSHRootConfiguration {
        let tailscaleSSHCheck = tailscaleSSHCheckConfiguration(
            credential: target.sshAuth.credential,
            broker: tailscaleSSHCheckChallengeBroker
        )
        return VoiceMuxSSHRootConfiguration(
            host: target.server.host,
            port: target.server.port,
            authenticationMethod: {
                try SSHAuthenticationMethodFactory.make(
                    username: target.sshAuth.username,
                    credential: target.sshAuth.credential
                )
            },
            hostKeyValidator: trustedHostStore.validator(for: target.server),
            connectTimeout: connectTimeout,
            authenticationTimeout: tailscaleSSHCheck?.authenticationTimeout,
            onTailscaleSSHCheck: tailscaleSSHCheck?.onEvent
        )
    }

    private static func tailscaleSSHCheckConfiguration(
        credential: ResolvedSSHAuth.Credential,
        broker: TailscaleSSHCheckChallengeBroker?
    ) -> TailscaleSSHCheckConfiguration? {
        guard credential == .none else { return nil }

        let onEvent: (@Sendable (TailscaleSSHCheckEvent) -> Void)?
        if let broker {
            onEvent = { event in
                broker.handle(event)
            }
        } else {
            onEvent = nil
        }

        return TailscaleSSHCheckConfiguration(
            authenticationTimeout: VoiceMuxConnectionTimeouts.tailscaleSSHAuthentication,
            onEvent: onEvent
        )
    }

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
    private enum DebugLiveEnvironmentKey {
        static let ephemeralStorage = "VOICEMUX_DEBUG_EPHEMERAL_STORAGE"
    }

    private enum DebugPublicKeyInstallOutcome: String {
        case passwordRequired
        case alreadyInstalled
    }

    private actor DebugPublicKeyInstallState {
        let requiresPassword: Bool
        var didAppend = false

        init(requiresPassword: Bool) {
            self.requiresPassword = requiresPassword
        }

        func run(
            credential: SSHCredential
        ) throws -> VoiceMuxSSHExecResult {
            switch credential {
            case .password:
                didAppend = true
            case .privateKey:
                if requiresPassword, !didAppend {
                    throw SSHClientError.allAuthenticationOptionsFailed
                }
            }

            return VoiceMuxSSHExecResult(
                exitStatus: 0,
                stdout: Data(),
                stderr: Data()
            )
        }
    }

    @MainActor
    static func uiTesting() throws -> VoiceMuxAppDependencies {
        showSoftwareKeyboardDespiteHardwareKeyboard()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceMuxUITesting", isDirectory: true)
        let trustedHostStore = TrustedHostStore(rootURL: root)
        let publicKeyInstallOutcome = VoiceMuxProcessEnvironment.current[
            "VOICEMUX_UI_TEST_PUBLIC_KEY_INSTALL_OUTCOME"
        ].flatMap(DebugPublicKeyInstallOutcome.init(rawValue:)) ?? .alreadyInstalled
        let publicKeyInstallState = DebugPublicKeyInstallState(
            requiresPassword: publicKeyInstallOutcome == .passwordRequired
        )
        let tailscaleSSHCheckChallenge = VoiceMuxProcessEnvironment.current[
            "VOICEMUX_UI_TEST_TAILSCALE_CHECK_BANNER"
        ].flatMap(TailscaleSSHCheckChallenge.parse(from:))
        let simulatesMissingTmux = VoiceMuxProcessEnvironment.current[
            "VOICEMUX_UI_TEST_TMUX_MISSING"
        ] == "1"
        // The saved password goes missing once the first discovery has listed the sessions, as a keychain can
        // lose it: the session is still listed (from that discovery), but opening it needs the password again.
        let losesCredentialAfterDiscovery = VoiceMuxProcessEnvironment.current[
            "VOICEMUX_UI_TEST_CREDENTIAL_LOST_AFTER_DISCOVERY"
        ] == "1"
        let serverFailure = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SERVER_FAILURE"]
            .flatMap(UITestServerFailure.init(rawValue:))
        let credentialStore = InMemorySSHCredentialStore()
        let scriptedAgent = uiTestingScriptedAgent()
        // A test that changes windows and panes has a simulated server that answers what it is asked.
        let simulatedTmux = SimulatedTmuxServer(environment: VoiceMuxProcessEnvironment.current)
        // The kept kitty uploads outlive a launch; a test that relaunches starts with none.
        if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_KITTY_CACHE"] == "reset" {
            KittyImageDiskCache.shared.dropAll()
        }
        // A simulated server keeps every pane of a window on screen unless its test asks for the zoom.
        let defaultZoomMultipaneWindows = simulatedTmux.map(\.zoomsMultipaneWindows) ?? deviceDefaultZoomMultipaneWindows
        // Kept drafts outlive a launch; a test starts with none unless it relaunches to read them back.
        if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_COMPOSER_DRAFTS"] != "keep" {
            ComposerDraftStore.shared.dropAll()
        }

        var dependencies = VoiceMuxAppDependencies(
            profileRepository: InMemoryConnectionProfileRepository(),
            settingsRepository: InMemoryTerminalSettingsRepository(
                settings: {
                    var settings = TerminalSettings.default
                    settings.zoomMultipaneWindowsByDefault = defaultZoomMultipaneWindows
                    if let toolbarKeys = uiTestingToolbarKeys() { settings.toolbarKeys = toolbarKeys }
                    // A test or screenshot that needs a theme other than the default names it.
                    settings = uiTestingSettings(settings, theme: VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_THEME"])
                    // A test that needs the terminal wider than the screen names its width, as a percent.
                    if let width = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_TERMINAL_WIDTH"]
                        .flatMap(Int.init) {
                        settings.terminalWidthPercent = width
                    }
                    // A test of the pinch to resize text starts with it on.
                    if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_PINCH_RESIZES_TEXT"] == "1" {
                        settings.pinchResizesText = true
                    }
                    return settings
                }()
            ),
            shortcutRepository: InMemoryShortcutRepository(),
            credentialStore: credentialStore,
            trustedHostStore: trustedHostStore,
            publicKeyInstaller: SSHPublicKeyInstaller(
                installationCommand: "exit 0",
                commandRunner: { _, credential, _, _ in
                    try await publicKeyInstallState.run(credential: credential)
                }
            ),
            transportFactory: { target, _, _ in
                if let serverFailure { return serverFailure.transport() }
                if simulatesMissingTmux {
                    // The launch script finds nothing to run, as the discovery did.
                    let marker = "\(RemoteProgramCommand.notFoundMarker): tmux"
                    return FailingTmuxControlTransport(error: SSHTmuxControlTransportError.remoteExit(
                        127,
                        diagnostics: SSHTmuxStartupDiagnostics(
                            stdoutByteCount: 0, stderrByteCount: marker.utf8.count, extendedDataByteCount: 0,
                            stderrPreview: marker, extendedDataPreview: nil, startupOutputPreview: nil, messages: marker
                        )
                    ))
                }
                // Each session attaches to its own copy of the simulated server, named as it was opened.
                if var simulatedTmux {
                    simulatedTmux.sessionName = target.workspace.sessionName
                    // The launch script names the server only for a session that exists, not one it creates.
                    simulatedTmux.printsIdentityAtStartup = target.opening == .attach
                    return SimulatedTmuxControlTransport(server: simulatedTmux)
                }
                return DeterministicTmuxControlTransport { uiTestingTransportChunks(viewport: $0) }
            },
            sshConnectionPrewarmer: { _, _, _ in
            },
            // The simulated server has no files to preview, unless a test asks for stand-ins: each is a text file
            // that names the path it stands for.
            terminalPreviewClientFactory: { _, _, _ in
                VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_PREVIEW_STUBS"] == "1"
                    ? uiTestingStubPreviewClient() : nil
            },
            // Nor any file to read.
            serverFileReader: { _, _, _, _, _ in throw CocoaError(.fileNoSuchFile) },
            // UI tests reach no real server: discovery and verification
            // answer like a server that signs in and whose tmux has only the
            // seeded session, if any.
            tmuxSessionDiscoverer: { target, _, sshRootService in
                if target.sshAuth.credential == .none, let tailscaleSSHCheckChallenge {
                    try await simulateTailscaleSSHCheck(
                        tailscaleSSHCheckChallenge,
                        sshRootService: sshRootService
                    )
                    return uiTestingTmuxListing(sessionNames: [])
                }
                if simulatesMissingTmux {
                    throw RemoteProgramFailure.notFound
                }
                if let error = serverFailure?.discoveryError {
                    throw error
                }
                if serverFailure == .noSessions {
                    return uiTestingTmuxListing(sessionNames: [])
                }
                if losesCredentialAfterDiscovery {
                    try await credentialStore.deleteCredential(identityID: target.sshAuth.identityID)
                }
                return uiTestingTmuxListing(
                    sessionNames: SimulatedSessionChanges.shared.applied(
                        to: (DebugConnectionProfileSeeder.seededSessionName().map { [$0] } ?? [])
                            + uiTestingExtraTmuxSessionNames()
                    )
                )
            },
            sshAccessVerifier: { target, _, sshRootService in
                // The setup wizard's sign-in check, failing as a test asks.
                switch VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SETUP_SERVER_CHECK"] {
                case "unreachable": throw ChannelError.connectTimeout(.seconds(10))
                case "authentication": throw SSHClientError.allAuthenticationOptionsFailed
                default: break
                }
                if target.sshAuth.credential == .none, let tailscaleSSHCheckChallenge {
                    try await simulateTailscaleSSHCheck(
                        tailscaleSSHCheckChallenge,
                        sshRootService: sshRootService
                    )
                }
            },
            shellHistoryReader: uiTestingShellHistoryReader(),
            // The simulated server's tmux, unless a test took it away.
            tmuxVersionReader: { _, _, _, _ in
                VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_TMUX_MISSING"] == "1" ? nil : "3.5a"
            },
            // UI tests reach no real server; setup's tmux plugin step uses its own fake.
            sshCommandRunner: { _, _, _, _, _ in throw SSHAccessVerificationError.commandFailed(status: 127) },
            tmuxConfigCache: InMemoryTmuxConfigCacheStore(),
            defaultZoomMultipaneWindows: defaultZoomMultipaneWindows,
            agentCredentialStore: scriptedAgent?.store ?? InMemoryAgentCredentialStore(),
            // Without a script the store is empty, so a launch fails before it asks for a transport.
            agentTransportFactory: scriptedAgent?.factory ?? { @MainActor @Sendable _ in
                ScriptedAgentTransport(script: AgentScript(steps: []))
            },
            agentMicrophonePermission: uiTestingMicrophonePermission() ?? LiveAgentMicrophonePermission()
        )
        dependencies.composerDraftStore = .shared
        return dependencies
    }

    /// The simulated server's shell history: `VOICEMUX_UI_TEST_SHELL_HISTORY`, its commands oldest first and
    /// separated by U+001E (none when unset), read after `VOICEMUX_UI_TEST_SHELL_HISTORY_DELAY_MS`, as a slow
    /// server would answer.
    private static func uiTestingShellHistoryReader() -> ShellHistoryReader {
        let environment = VoiceMuxProcessEnvironment.current
        let commands = environment["VOICEMUX_UI_TEST_SHELL_HISTORY"].map {
            $0.split(separator: "\u{1e}", omittingEmptySubsequences: true).map(String.init)
        } ?? []
        let delay = environment["VOICEMUX_UI_TEST_SHELL_HISTORY_DELAY_MS"].flatMap(Int.init) ?? 0
        return { _, _, _, shell, limit in
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            // With what the simulated server's shells have run since, newest last.
            let all = commands + SimulatedShellHistoryLog.shared.all
            return ShellHistory(shell: shell, entries: ShellHistory.recent(all, limit: limit))
        }
    }

    /// With a scripted agent, the microphone is granted unless `VOICEMUX_UI_TEST_MIC_PERMISSION=denied`, so UI
    /// tests never raise the system prompt. Nil without a script.
    private static func uiTestingMicrophonePermission() -> (any AgentMicrophonePermission)? {
        let environment = VoiceMuxProcessEnvironment.current
        guard let name = environment["VOICEMUX_UI_TEST_AGENT_SCRIPT"], !name.isEmpty else { return nil }
        let delay = environment["VOICEMUX_UI_TEST_MIC_PERMISSION_DELAY_MS"].flatMap(Int.init).map { Duration.milliseconds($0) }
        return FixedAgentMicrophonePermission(
            granted: environment["VOICEMUX_UI_TEST_MIC_PERMISSION"] != "denied", delay: delay ?? .zero
        )
    }

    /// With `VOICEMUX_UI_TEST_AGENT_SCRIPT=<fixture name>`, the agent replays that bundled script and its
    /// configuration is a stand-in, so the agent can be launched without Settings. Its host server name is
    /// `VOICEMUX_UI_TEST_AGENT_HOST_SERVER_NAME`, unset without it.
    private static func uiTestingScriptedAgent() -> (
        store: any AgentCredentialStore,
        factory: @MainActor @Sendable (AgentConfiguration) -> any AgentTransport
    )? {
        guard let name = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_AGENT_SCRIPT"], !name.isEmpty else {
            return nil
        }
        let store = InMemoryAgentCredentialStore(
            configuration: AgentConfiguration(
                agentID: "ui-test", tokenEndpoint: nil, voiceEnabled: true,
                hostServerName: VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_AGENT_HOST_SERVER_NAME"]
            )
        )
        return (store, { _ in
            let script: AgentScript
            do {
                script = try AgentScript.load(named: name)
            } catch {
                // A missing or broken fixture shows as a failed conversation rather than a silent one.
                script = AgentScript(steps: [
                    AgentScript.Step(on: .start, emit: [.phase(.failed(message: "No agent script named \(name)."))]),
                ])
            }
            let transport = ScriptedAgentTransport(script: script)
            let autoSend = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_AGENT_AUTOSEND"]
            transport.autoSendText = autoSend?.isEmpty == false ? autoSend : nil
            let generation = AgentDebugProbeModel.shared.beginTransport()
            transport.onLogChange = { AgentDebugProbeModel.shared.setTransportLog($0, generation: generation) }
            return transport
        })
    }

    /// A simulator with "Connect Hardware Keyboard" on, as its headless test clones inherit, keeps the software
    /// keyboard off screen, and the tests that bring it up wait for it in vain. Dropping each input mode's hardware
    /// layout brings it back, as KIF and others do. Debug builds under UI testing only.
    @MainActor
    private static func showSoftwareKeyboardDespiteHardwareKeyboard() {
        #if DEBUG && targetEnvironment(simulator)
        let setHardwareLayout = NSSelectorFromString("setHardwareLayout:")
        for mode in UITextInputMode.activeInputModes where mode.responds(to: setHardwareLayout) {
            mode.perform(setHardwareLayout, with: nil)
        }
        #endif
    }

    /// The toolbar's keys from the comma-separated raw values in `VOICEMUX_UI_TEST_TOOLBAR_KEYS`, so a test can
    /// start with more keys than fit.
    /// `settings` with the theme a UI test names by its raw value, chosen on this device as Settings would choose it,
    /// so it wins over the built-in default; unchanged for no name or an unknown one.
    static func uiTestingSettings(_ settings: TerminalSettings, theme name: String?) -> TerminalSettings {
        guard let theme = name.flatMap(TerminalTheme.init(rawValue:)) else { return settings }
        var chosen = settings
        chosen.theme = theme
        chosen.overriddenKeys.insert(.theme)
        return chosen
    }

    private static func uiTestingToolbarKeys() -> TerminalToolbarKeys? {
        let keys = (VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_TOOLBAR_KEYS"] ?? "")
            .split(separator: ",")
            .compactMap { TerminalToolbarKey(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
        return keys.isEmpty ? nil : TerminalToolbarKeys(keys)
    }

    /// More sessions the simulated server's tmux lists after the seeded one, from the comma-separated
    /// `VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS`, so a test can switch between two. Each attaches like the seeded one.
    /// A server that fails as `VOICEMUX_UI_TEST_SERVER_FAILURE` names, for the tests and screenshots of each
    /// error state: discovery and every session fail as the real server would.
    private enum UITestServerFailure: String {
        /// Nothing answers at the address.
        case unreachable
        /// The server turns the saved credentials down.
        case authentication
        /// The server lists the session, but it has ended by the time it is opened.
        case sessionEnded
        /// tmux runs on the server with no sessions at all.
        case noSessions

        var discoveryError: (any Error)? {
            switch self {
            case .unreachable: ChannelError.connectTimeout(.seconds(10))
            case .authentication: SSHClientError.allAuthenticationOptionsFailed
            case .sessionEnded, .noSessions: nil
            }
        }

        func transport() -> any TmuxControlTransport {
            if let discoveryError {
                return FailingTmuxControlTransport(error: discoveryError)
            }
            // tmux refuses the attach before the session ever shows, as for a session that has gone.
            return DeterministicTmuxControlTransport(chunks: [Data("can't find session: gone\n".utf8)])
        }
    }

    /// A transport whose start fails with `error`, as connecting to a server that fails does.
    private actor FailingTmuxControlTransport: TmuxControlTransport {
        nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>
        private let error: any Error

        init(error: any Error) {
            self.error = error
            receivedBytes = AsyncThrowingStream { $0.finish() }
        }

        func start(initialViewport: TmuxControlViewport?) async throws { throw error }
        func send(_ data: Data) async throws { throw error }
        func close(disposition: TmuxControlTransportCloseDisposition) async {}
    }

    private static func uiTestingExtraTmuxSessionNames() -> [String] {
        (VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func uiTestingTmuxListing(sessionNames: [String]) -> SessionListing {
        SessionListing(
            executablePath: "/usr/bin/tmux",
            sessions: sessionNames.map { DiscoveredSession(name: $0, isRunning: true) }
        )
    }

    /// Presents `challenge` as the server's Tailscale SSH check and waits
    /// until the user cancels it.
    private static func simulateTailscaleSSHCheck(
        _ challenge: TailscaleSSHCheckChallenge,
        sshRootService: VoiceMuxSSHRootService
    ) async throws {
        let suspension = AsyncThrowingStream.makeStream(of: Void.self)
        let request = TailscaleSSHCheckRequest(
            id: UUID(),
            challenge: challenge,
            cancel: {
                suspension.continuation.finish(throwing: CancellationError())
            }
        )
        sshRootService.tailscaleSSHCheckChallengeBroker.handle(.presented(request))
        defer {
            sshRootService.tailscaleSSHCheckChallengeBroker.handle(.finished(request.id))
            suspension.continuation.finish()
        }
        for try await _ in suspension.stream {
        }
    }

    /// The canned attach, in a window of the client's size, as tmux sizes the window for its only client;
    /// `VOICEMUX_UI_TEST_TMUX_FIXED_SIZE=1` keeps it 83x44 whatever the client's size, as another client would.
    private static func uiTestingTransportChunks(viewport: TmuxControlViewport?) -> [Data] {
        guard VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_INPUT_READY"] == "1" else {
            return []
        }
        guard VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_TMUX_FIXED_SIZE"] != "1",
              let viewport, viewport.columns > 0, viewport.rows > 0
        else { return [uiTestingTmuxTranscript()] }
        return [uiTestingTmuxTranscript(columns: viewport.columns, rows: viewport.rows)]
    }

    /// What the simulated server's tmux sends an attaching client with one
    /// pane, at a prompt, in a window `columns` by `rows`.
    static func uiTestingTmuxTranscript(columns: UInt16 = 83, rows: UInt16 = 44, sessionName: String = "main") -> Data {
        // tmux answers commands in the order they are sent: the version,
        // refresh-client, list-windows, the session controller's zoom-marks
        // query (its topology callback sends it ahead of the panes' loading),
        // then GhosttyKit's `list-panes -s -F` and its four captures. The pane
        // line needs every field of that format, through pane_current_command
        // and pane_current_path, or the client rejects the attach.
        let paneState = "%0;\(columns);\(rows);0;0;1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;0;0;"
            + "\(max(rows, 1) - 1);8,16;zsh;/home/demo\n"
        let body = "\(columns)x\(rows),0,0,0"
        let layout = SimulatedTmuxServer.checksum(body) + "," + body
        let window = "$42 @0 1 %0 \(columns) \(rows) \(layout) \(layout) window-0\n"
        let transcript = "%begin 1 1 0\n%end 1 1 0\n%session-changed $42 \(sessionName)\n"
            + "%begin 2 2 1\n3.1\n%end 2 2 1\n"
            + "%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n\(window)%end 4 4 1\n"
            + "%begin 5 5 1\n@0 0 \n%end 5 5 1\n"
            + "%begin 6 6 1\n\(paneState)%end 6 6 1\n"
            + (7...10).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        return Data(transcript.utf8)
    }
#endif

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
    @discardableResult
    func seedDebugConnectionIfRequested() async throws -> Bool {
        try await debugConnectionSeeder(profileRepository, credentialStore)
    }

    private static func liveDebugConnectionSeeder(
        profileRepository: any ConnectionProfileRepository,
        credentialStore: any SSHCredentialStore
    ) async throws -> Bool {
        try await DebugConnectionProfileSeeder.seedIfRequested(
            profileRepository: profileRepository,
            credentialStore: credentialStore
        )
    }
#else
    private static func liveDebugConnectionSeeder(
        profileRepository: any ConnectionProfileRepository,
        credentialStore: any SSHCredentialStore
    ) async throws -> Bool {
        false
    }
#endif
}

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
private actor InMemoryConnectionProfileRepository: ConnectionProfileRepository {
    private var servers: [SavedServer] = []
    private var workspaces: [SavedWorkspace] = []
    private var identities: [SSHIdentity] = []

    func loadSnapshot() async throws -> ConnectionLibrarySnapshot {
        let serverIDs = Set(servers.map(\.id))
        return ConnectionLibrarySnapshot(
            servers: serverOrder.isEmpty ? servers.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            } : servers,
            workspaces: workspaces.filter { serverIDs.contains($0.serverID) },
            identities: identities.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        ).orderingServers(by: serverOrder)
    }

    func loadProfile() async throws -> (SavedServer, SavedWorkspace)? {
        try await loadSnapshot().latestProfile
    }

    func saveServerOrder(_ ids: [SavedServer.ID]) async throws {
        serverOrder = ids
    }

    private var serverOrder: [SavedServer.ID] = []

    func saveServer(_ server: SavedServer) async throws {
        upsert(server, into: &servers)
    }

    func saveWorkspace(_ workspace: SavedWorkspace) async throws {
        guard servers.contains(where: { $0.id == workspace.serverID }) else {
            throw ConnectionProfileRepositoryError.missingServer(workspace.serverID)
        }

        upsert(workspace, into: &workspaces)
    }

    func saveIdentity(_ identity: SSHIdentity) async throws {
        upsert(identity, into: &identities)
    }

    func saveIdentityProfile(
        identity: SSHIdentity,
        server: SavedServer,
        workspace: SavedWorkspace
    ) async throws {
        upsert(identity, into: &identities)
        upsert(server, into: &servers)
        upsert(workspace, into: &workspaces)
    }

    func saveProfile(server: SavedServer, workspace: SavedWorkspace) async throws {
        upsert(server, into: &servers)
        upsert(workspace, into: &workspaces)
    }

    func deleteServer(id: SavedServer.ID) async throws {
        servers.removeAll { $0.id == id }
        workspaces.removeAll { $0.serverID == id }
    }

    func deleteWorkspace(id: SavedWorkspace.ID) async throws {
        workspaces.removeAll { $0.id == id }
    }

    func deleteIdentity(id: SSHIdentity.ID) async throws {
        identities.removeAll { $0.id == id }
    }

    private func upsert<Element: Identifiable>(_ element: Element, into elements: inout [Element]) where Element.ID: Equatable {
        if let index = elements.firstIndex(where: { $0.id == element.id }) {
            elements[index] = element
        } else {
            elements.append(element)
        }
    }
}

private actor InMemoryTerminalSettingsRepository: TerminalSettingsRepository {
    private var settings: TerminalSettings

    init(settings: TerminalSettings = .default) {
        self.settings = settings
    }

    func loadSettings() async throws -> TerminalSettings {
        settings
    }

    func saveSettings(_ settings: TerminalSettings) async throws {
        self.settings = settings
    }
}

private actor InMemoryShortcutRepository: ShortcutRepository {
    private var snapshot: ShortcutStoreSnapshot
    private let starters: [StarterShortcut]

    init(
        snapshot: ShortcutStoreSnapshot = ShortcutStoreSnapshot(),
        starters: [StarterShortcut] = StarterShortcuts.all
    ) {
        self.snapshot = snapshot
        self.starters = starters
    }

    func loadSnapshot() async throws -> ShortcutStoreSnapshot {
        snapshot.installMissingStarters(starters)
        return snapshot
    }

    func saveSnapshot(_ snapshot: ShortcutStoreSnapshot) async throws {
        self.snapshot = snapshot
    }
}

private actor InMemorySSHCredentialStore: SSHCredentialStore {
    private var credentials: [UUID: SSHCredential] = [:]

    func loadCredential(identityID: SSHIdentity.ID) async throws -> SSHCredential? {
        credentials[identityID]
    }

    func saveCredential(_ credential: SSHCredential, identityID: SSHIdentity.ID) async throws {
        credentials[identityID] = credential
    }

    func deleteCredential(identityID: SSHIdentity.ID) async throws {
        credentials.removeValue(forKey: identityID)
    }
}
#endif


#if DEBUG || VOICEMUX_LIVE_UI_TESTING
/// A preview client for UI tests whose every file is text naming the path it was opened for.
private func uiTestingStubPreviewClient() -> TerminalPreviewClient {
    TerminalPreviewClient(
        loadFile: { remotePath in
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("VoiceMuxPreviewStub-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let name = URL(fileURLWithPath: remotePath).lastPathComponent
            let url = directory.appendingPathComponent(name.isEmpty ? "Preview" : name)
            // An indented line too long for the phone, so its wrapped rows show where they continue.
            let wrapped = "    \"note\": \"an indented line long enough to wrap on a phone, its rows continuing under its text\""
            // A test that needs a page long enough to scroll asks for that many more lines.
            let extraLines = Int(VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_PREVIEW_STUB_LINES"] ?? "") ?? 0
            let more = (0..<max(0, extraLines)).map { String(format: "stand-in line %03d\n", $0 + 1) }.joined()
            try Data("stand-in for \(remotePath)\n{\n\(wrapped)\n}\n\(more)".utf8).write(to: url)
            return TerminalPreviewFileResource(url: url, directoryURL: directory)
        },
        openStaticHTML: { _ in throw TerminalPreviewFileError.unsupported },
        // A local address opens a page on the phone's own loopback, standing in for the forward to the server's.
        openLiveWeb: { target in
            let (server, port) = try await UITestLocalWebServer.start()
            return try TerminalPreviewLiveWebResource(target: target, localPort: port, closeForward: { server.stop() })
        },
        homeDirectory: { "/home/tester" }
    )
}
#endif
