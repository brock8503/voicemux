import CryptoKit
import Foundation
import GhosttyKit
import NIOConcurrencyHelpers
import SwiftUI
import UIKit
import XCTest
@testable import VoiceMux

// The root model harness that VoiceMuxRootModelTests and the agent journey tests build their models with.

/// The harness builder lives on every test case so `makeRootModelFixture` can offer it to tests in
/// other files.
@MainActor
extension XCTestCase {
    func makeRootModelHarness(
        servers: [SavedServer] = [],
        workspaces: [SavedWorkspace] = [],
        identities: [SSHIdentity] = [],
        settings: TerminalSettings = .default,
        settingsRepository: (any TerminalSettingsRepository)? = nil,
        tmuxConfigCache: (any TmuxConfigCacheStore)? = nil,
        transportFactory: (@Sendable (
            SessionTarget,
            TrustedHostStore,
            VoiceMuxSSHRootService
        ) -> any TmuxControlTransport)? = nil,
        sshConnectionPrewarmer: (@Sendable (
            SessionTarget,
            TrustedHostStore,
            VoiceMuxSSHRootService
        ) async -> Void)? = nil,
        sshConnectionChecker: (@Sendable (String, VoiceMuxSSHRootService) async -> Void)? = nil,
        networkPath: TestNetworkPath = TestNetworkPath(),
        attachmentTransferServiceFactory: (@Sendable (
            SessionTarget,
            TrustedHostStore,
            VoiceMuxSSHRootService
        ) -> any GhosttyAttachmentTransferService)? = nil,
        tmuxSessionDiscoverer: (@Sendable (
            SessionTarget,
            TrustedHostStore,
            VoiceMuxSSHRootService
        ) async throws -> [String])? = nil,
        sshAccessVerifier: (@Sendable (
            SessionTarget,
            TrustedHostStore,
            VoiceMuxSSHRootService
        ) async throws -> Void)? = nil,
        publicKeyInstaller: SSHPublicKeyInstaller? = nil,
        terminalScreenModelFactory: VoiceMuxRootModel.TerminalScreenModelFactory? = nil,
        agentConfiguration: AgentConfiguration? = AgentConfiguration(
            agentID: "test-agent",
            tokenEndpoint: nil,
            voiceEnabled: true
        ),
        agentScript: AgentScript = .liveOnStart,
        agentTestEnvironment: [String: String] = [:],
        agentMicrophonePermission: (any AgentMicrophonePermission)? = nil,
        composer: GhosttyComposerModel? = nil,
        reconnectLog: VoiceMuxReconnectLog = VoiceMuxReconnectLog(),
        logger: VoiceMuxLogger = .shared,
        serverFileReader: VoiceMuxAppDependencies.ServerFileReader? = nil,
        composerDraftStore: ComposerDraftStore? = nil,
        // Not the shared one by default: a test's words would stay learned on the simulator.
        composerVocabulary: ComposerVocabulary = ComposerVocabulary(learn: { _ in }, hasLearned: { _ in false }, defaults: nil)
    ) -> VoiceMuxRootModelHarness {
        let profileRepository = TestConnectionProfileRepository(
            servers: servers,
            workspaces: workspaces,
            identities: identities
        )
        let settingsRepository = settingsRepository ?? TestTerminalSettingsRepository(settings: settings)
        let shortcutRepository = FileBackedShortcutRepository(rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let credentialStore = RootModelTestSSHCredentialStore()
        let credentialHelper = TestServerCredentialStore(
            profileRepository: profileRepository,
            credentialStore: credentialStore
        )
        let trustedHostRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let trustedHostStore = TrustedHostStore(rootURL: trustedHostRoot)
        let resolvedTransportFactory = transportFactory ?? { _, _, _ in
            DeterministicTmuxControlTransport(chunks: [])
        }
        let resolvedSSHConnectionPrewarmer = sshConnectionPrewarmer ?? { _, _, _ in }
        let resolvedAttachmentTransferServiceFactory = attachmentTransferServiceFactory ?? { _, _, _ in
            FailingGhosttyAttachmentTransferService()
        }
        let resolvedTmuxSessionDiscoverer = tmuxSessionDiscoverer ?? { _, _, _ in [] }
        let resolvedPublicKeyInstaller = publicKeyInstaller ?? makePublicKeyInstaller(
            recorder: RootModelPublicKeyInstallerRecorder(results: [])
        )
        let resolvedTerminalScreenModelFactory = terminalScreenModelFactory ?? makeTestTerminalScreenModel
        let agentCredentialStore = InMemoryAgentCredentialStore(configuration: agentConfiguration)
        let agentTransports = RecordingAgentTransportFactory(script: agentScript)
        var dependencies = VoiceMuxAppDependencies(
            profileRepository: profileRepository,
            settingsRepository: settingsRepository,
            shortcutRepository: shortcutRepository,
            credentialStore: credentialStore,
            trustedHostStore: trustedHostStore,
            publicKeyInstaller: resolvedPublicKeyInstaller,
            transportFactory: resolvedTransportFactory,
            sshConnectionPrewarmer: resolvedSSHConnectionPrewarmer,
            sshConnectionChecker: sshConnectionChecker ?? { _, _ in },
            attachmentTransferServiceFactory: resolvedAttachmentTransferServiceFactory,
            serverFileReader: serverFileReader ?? { _, _, _, _, _ in throw CocoaError(.fileNoSuchFile) },
            tmuxSessionDiscoverer: { target, trustedHostStore, sshRootService in
                SessionListing(
                    executablePath: VoiceMuxRootModelTests.tmuxPath,
                    sessions: try await resolvedTmuxSessionDiscoverer(target, trustedHostStore, sshRootService)
                        .map { DiscoveredSession(name: $0, isRunning: true) }
                )
            },
            sshAccessVerifier: sshAccessVerifier ?? { _, _, _ in },
            debugConnectionSeeder: { _, _ in false },
            tmuxConfigCache: tmuxConfigCache ?? InMemoryTmuxConfigCacheStore(),
            agentCredentialStore: agentCredentialStore,
            agentTransportFactory: { configuration in agentTransports.make(configuration) },
            agentMicrophonePermission: agentMicrophonePermission ?? LiveAgentMicrophonePermission()
        )
        dependencies.agentTestEnvironment = agentTestEnvironment
        (dependencies.composerDraftStore, dependencies.unreachableRetryClock) = (composerDraftStore, StoppedClock())

        return VoiceMuxRootModelHarness(
            model: VoiceMuxRootModel(
                dependencies: dependencies,
                terminalScreenModelFactory: resolvedTerminalScreenModelFactory,
                composer: composer ?? GhosttyComposerModel(),
                reconnectLog: reconnectLog,
                logger: logger,
                composerVocabulary: composerVocabulary,
                makeNetworkPathObserver: { onUsablePathChange in
                    networkPath.attach(onUsablePathChange)
                    return networkPath
                }
            ),
            profileRepository: profileRepository,
            settingsRepository: settingsRepository,
            credentialHelper: credentialHelper,
            credentialStore: credentialStore,
            trustedHostRoot: trustedHostRoot,
            agentCredentialStore: agentCredentialStore,
            agentTransports: agentTransports
        )
    }

    func makePublicKeyInstaller(
        recorder: RootModelPublicKeyInstallerRecorder
    ) -> SSHPublicKeyInstaller {
        SSHPublicKeyInstaller(
            installationCommand: "fixture installation command",
            commandRunner: { target, credential, command, stdin in
                try await recorder.run(
                    target: target,
                    credential: credential,
                    command: command,
                    stdin: stdin
                )
            }
        )
    }
}

struct VoiceMuxRootModelHarness {
    let model: VoiceMuxRootModel
    let profileRepository: TestConnectionProfileRepository
    let settingsRepository: any TerminalSettingsRepository
    let credentialHelper: TestServerCredentialStore
    let credentialStore: RootModelTestSSHCredentialStore
    let trustedHostRoot: URL
    let agentCredentialStore: InMemoryAgentCredentialStore
    let agentTransports: RecordingAgentTransportFactory
}

/// Makes a scripted agent transport for each launch and keeps them, with the configurations asked for.
@MainActor
final class RecordingAgentTransportFactory {
    private let script: AgentScript
    private(set) var created: [ScriptedAgentTransport] = []
    private(set) var configurations: [AgentConfiguration] = []

    init(script: AgentScript) {
        self.script = script
    }

    func make(_ configuration: AgentConfiguration) -> any AgentTransport {
        let transport = ScriptedAgentTransport(script: script)
        created.append(transport)
        configurations.append(configuration)
        return transport
    }
}

@MainActor
func makeTestTerminalScreenModel(
    target: SessionTarget,
    sessionInstanceID: UUID,
    transportFactory: @escaping TmuxScreenModel.TransportFactory,
    onRuntimeStateChange: @escaping (TerminalRuntimeStateUpdate) -> Void,
    initialClientSize: TmuxSessionController.ClientSize?,
    kittyImageSource: TmuxSessionController?
) -> TmuxScreenModel {
    TmuxScreenModel(
        target: target,
        sessionInstanceID: sessionInstanceID,
        transportFactory: transportFactory,
        onRuntimeStateChange: onRuntimeStateChange,
        initialClientSize: initialClientSize ?? .rootModelTestViewport,
        kittyImageSource: kittyImageSource
    )
}

extension TmuxSessionController.ClientSize {
    static let rootModelTestViewport = Self(cols: 47, rows: 38)
}

struct FailingGhosttyAttachmentTransferService: GhosttyAttachmentTransferService {
    func prepare() async {}

    func transfer(
        _ job: GhosttyAttachmentTransferJob,
        progress: @escaping GhosttyAttachmentTransferProgressHandler
    ) async throws -> GhosttyAttachmentTransferResult {
        _ = job
        _ = progress
        throw GhosttyAttachmentTransferError.noSources
    }
}

actor TestConnectionProfileRepository: ConnectionProfileRepository {
    private var servers: [SavedServer]
    private var workspaces: [SavedWorkspace]
    private var identities: [SSHIdentity]
    private var saveServerError: Error?
    private var suspendedLoadError: Error?
    private var suspendedLoadContinuation: CheckedContinuation<Void, Never>?
    private var suspendedLoadWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        servers: [SavedServer] = [],
        workspaces: [SavedWorkspace] = [],
        identities: [SSHIdentity] = []
    ) {
        self.servers = servers
        self.workspaces = workspaces
        let existingIdentityIDs = Set(identities.map(\.id))
        self.identities = identities + servers.compactMap { server in
            guard !existingIdentityIDs.contains(server.identityID) else { return nil }
            return SSHIdentity(
                id: server.identityID,
                name: server.displayName,
                authenticationKind: .password
            )
        }
    }

    func loadSnapshot() async throws -> ConnectionLibrarySnapshot {
        if let suspendedLoadError {
            self.suspendedLoadError = nil
            let waiters = suspendedLoadWaiters
            suspendedLoadWaiters.removeAll()
            await withCheckedContinuation { continuation in
                suspendedLoadContinuation = continuation
                for waiter in waiters {
                    waiter.resume()
                }
            }
            throw suspendedLoadError
        }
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
        try await beforeServerOrderSave?(ids)
        serverOrder = ids
        afterServerOrderSave?(ids)
    }

    private var serverOrder: [SavedServer.ID] = []
    private var beforeServerOrderSave: (@Sendable ([SavedServer.ID]) async throws -> Void)?
    private var afterServerOrderSave: (@Sendable ([SavedServer.ID]) -> Void)?

    func observeServerOrderSaves(
        before: @escaping @Sendable ([SavedServer.ID]) async throws -> Void,
        after: @escaping @Sendable ([SavedServer.ID]) -> Void
    ) {
        beforeServerOrderSave = before
        afterServerOrderSave = after
    }

    func saveServer(_ server: SavedServer) async throws {
        if let saveServerError {
            self.saveServerError = nil
            throw saveServerError
        }
        upsert(server, into: &servers)
    }

    func failNextSaveServer(with error: Error) {
        saveServerError = error
    }

    func suspendNextLoad(thenThrow error: Error) {
        suspendedLoadError = error
    }

    func waitForSuspendedLoad() async {
        guard suspendedLoadContinuation == nil else { return }
        await withCheckedContinuation { continuation in
            suspendedLoadWaiters.append(continuation)
        }
    }

    func resumeSuspendedLoad() {
        suspendedLoadContinuation?.resume()
        suspendedLoadContinuation = nil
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

actor TestTerminalSettingsRepository: TerminalSettingsRepository {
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

actor TestServerCredentialStore {
    private let profileRepository: TestConnectionProfileRepository
    private let credentialStore: RootModelTestSSHCredentialStore

    init(
        profileRepository: TestConnectionProfileRepository,
        credentialStore: RootModelTestSSHCredentialStore
    ) {
        self.profileRepository = profileRepository
        self.credentialStore = credentialStore
    }

    func loadPassword(for serverID: SavedServer.ID) async throws -> String? {
        let snapshot = try await profileRepository.loadSnapshot()
        guard
            let server = snapshot.server(id: serverID),
            let identity = snapshot.identity(id: server.identityID),
            case .password(let password) = try await credentialStore.loadCredential(identityID: identity.id)
        else {
            return nil
        }
        return password
    }

    func savePassword(_ password: String, for serverID: SavedServer.ID) async throws {
        let snapshot = try await profileRepository.loadSnapshot()
        guard
            let server = snapshot.server(id: serverID),
            let identity = snapshot.identity(id: server.identityID)
        else {
            return
        }
        try await credentialStore.saveCredential(
            .password(password),
            identityID: identity.id
        )
    }

    func deletePassword(for serverID: SavedServer.ID) async throws {
        let snapshot = try await profileRepository.loadSnapshot()
        guard
            let server = snapshot.server(id: serverID),
            let identity = snapshot.identity(id: server.identityID)
        else {
            return
        }
        try await credentialStore.deleteCredential(identityID: identity.id)
    }
}

actor RootModelTestSSHCredentialStore: SSHCredentialStore {
    private var credentials: [UUID: SSHCredential] = [:]
    private var shouldSuspendNextLoad = false
    private var suspendedLoadContinuation: CheckedContinuation<Void, Never>?
    private var suspendedLoadWaiters: [CheckedContinuation<Void, Never>] = []

    func loadCredential(identityID: UUID) async throws -> SSHCredential? {
        if shouldSuspendNextLoad {
            shouldSuspendNextLoad = false
            let waiters = suspendedLoadWaiters
            suspendedLoadWaiters.removeAll()
            await withCheckedContinuation { continuation in
                suspendedLoadContinuation = continuation
                for waiter in waiters {
                    waiter.resume()
                }
            }
        }
        return credentials[identityID]
    }

    func saveCredential(_ credential: SSHCredential, identityID: UUID) async throws {
        credentials[identityID] = credential
    }

    func deleteCredential(identityID: UUID) async throws {
        credentials.removeValue(forKey: identityID)
    }

    func credentialsSnapshot() -> [UUID: SSHCredential] {
        credentials
    }

    func suspendNextLoad() {
        shouldSuspendNextLoad = true
    }

    func waitForSuspendedLoad() async {
        guard suspendedLoadContinuation == nil else { return }
        await withCheckedContinuation { continuation in
            suspendedLoadWaiters.append(continuation)
        }
    }

    func resumeSuspendedLoad() {
        suspendedLoadContinuation?.resume()
        suspendedLoadContinuation = nil
    }
}
