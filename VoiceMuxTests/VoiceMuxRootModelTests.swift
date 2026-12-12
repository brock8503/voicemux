import CryptoKit
import GhosttyKit
import Combine
import NIOConcurrencyHelpers
import NIOCore
import Observation
@preconcurrency import Citadel
import SwiftUI
import UIKit
import XCTest
@testable import VoiceMux

extension SavedServer {
    init(
        id: UUID = UUID(),
        identityID: SSHIdentity.ID = UUID(),
        displayName: String,
        host: String,
        port: Int = 22,
        username: String
    ) {
        self.init(
            id: id,
            displayName: displayName,
            host: host,
            port: port,
            username: username,
            identityID: identityID
        )
    }
}

@MainActor
final class VoiceMuxRootModelTests: XCTestCase {
    func testAppLifecycleProjectionMapsScenePhases() {
        XCTAssertEqual(VoiceMuxAppLifecycleProjection(scenePhase: .active).appLifecyclePhase, .active)
        XCTAssertEqual(VoiceMuxAppLifecycleProjection(scenePhase: .inactive).appLifecyclePhase, .inactive)
        XCTAssertEqual(VoiceMuxAppLifecycleProjection(scenePhase: .background).appLifecyclePhase, .background)
    }

    func testLaunchDiscoveryDoesNotPersistAvailableSessionsAndConnectsDiscoveredSession() async throws {
        let pair = makePasswordBackedServer()
        let existing = SavedWorkspace(
            serverID: pair.server.id,
            sessionName: "main",
            lastOpenedAt: Date(timeIntervalSince1970: 100)
        )
        let stale = SavedWorkspace(serverID: pair.server.id, sessionName: "stale")
        let discoverer = RecordingTmuxSessionDiscoverer(results: [.success(["main", "ops", "ops"])])
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [existing, stale],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        let didLoadSessions = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux
                == SessionDiscoveryState.idle.finishingRefresh(with: tmuxListing(["main", "ops"]))
        }
        XCTAssertTrue(didLoadSessions)

        XCTAssertEqual(harness.model.library.workspace(id: existing.id), existing)
        XCTAssertEqual(harness.model.library.workspace(id: stale.id), stale)
        XCTAssertNil(harness.model.library.workspaces.first { $0.sessionName == "ops" })
        XCTAssertFalse(
            SessionReconciliation.includesSavedWorkspace(
                stale,
                discoveries: harness.model.sessionDiscoveries
            )
        )
        let discoveredServerIDs = await discoverer.targets().map(\.server.id)
        XCTAssertEqual(discoveredServerIDs, [pair.server.id])

        await harness.model.connectToDiscoveredSession(SessionLocator(backend: .tmux, name: "ops"), on: pair.server.id)
        let opened = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(opened.target.workspace.sessionName, "ops")
        XCTAssertNotNil(harness.model.library.workspace(id: opened.id))
    }

    /// At launch the app knows a server's saved sessions, not which of them tmux still has: until the server's first
    /// list of its sessions answers, Home and the switcher show none of them, so sessions tmux lost (to a crash, or
    /// killed from elsewhere) never show, nor count on the server's row, only to drop out a moment later. An open
    /// session shows regardless; a list that fails shows them all, to try.
    func testLaunchShowsNoSavedSessionUntilTheServersFirstListConfirmsIt() async throws {
        let pair = makePasswordBackedServer()
        let alive = SavedWorkspace(
            serverID: pair.server.id, sessionName: "init", lastOpenedAt: Date(timeIntervalSince1970: 300)
        )
        let lost = SavedWorkspace(
            serverID: pair.server.id, sessionName: "test", lastOpenedAt: Date(timeIntervalSince1970: 200)
        )
        let discoverer = SuspendingTmuxSessionDiscoverer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [alive, lost],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        func shown(_ workspace: SavedWorkspace) -> Bool {
            SessionReconciliation.includesSavedWorkspace(workspace, discoveries: harness.model.sessionDiscoveries)
        }

        await harness.model.load()
        await discoverer.waitForCall()
        XCTAssertEqual(harness.model.sessionDiscovery(for: pair.server.id).tmux.phase, .loading)
        XCTAssertFalse(shown(alive), "a session no list has confirmed shows before the server's first list")
        XCTAssertFalse(shown(lost), "a session tmux no longer has shows before the server's first list")

        await discoverer.resumeAll(with: ["init"])
        let didList = await waitUntil { harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .loaded }
        XCTAssertTrue(didList)
        XCTAssertTrue(shown(alive))
        XCTAssertFalse(shown(lost))

        // A refresh after that keeps showing what the last list confirmed while it runs.
        harness.model.refreshSessions(for: pair.server.id)
        await discoverer.waitForCall()
        XCTAssertTrue(shown(alive))
        XCTAssertFalse(shown(lost))
        await discoverer.resumeAll(with: ["init"])
    }

    /// A server's row shows no count while its first list is out and its saved sessions wait for it, and its count
    /// once the list came, failed or took longer than the wait.
    func testAServersCountIsUnknownOnlyWhileItsFirstListIsHeld() {
        let serverID = SavedServer.ID()
        func awaits(_ state: SessionDiscoveryState?) -> Bool {
            SessionReconciliation.awaitsFirstList(
                on: serverID,
                discoveries: state.map { [serverID: ServerSessionDiscovery(tmux: $0)] } ?? [:]
            )
        }
        let held = SessionDiscoveryState.idle.startingRefresh()
        XCTAssertTrue(awaits(held))
        XCTAssertFalse(awaits(nil))
        XCTAssertFalse(awaits(.idle))
        XCTAssertFalse(awaits(held.releasingSavedSessions()))
        XCTAssertFalse(awaits(held.failingRefresh()))
        let listed = held.finishingRefresh(with: tmuxListing(["init"]))
        XCTAssertFalse(awaits(listed))
        XCTAssertFalse(awaits(listed.startingRefresh()), "a later refresh keeps the count the last list gave")
    }

    /// A server whose first list is slower than `firstSessionListWait` (one that doesn't answer, or a sign-in that
    /// waits on the user) shows its saved sessions from then, so they can still be tried.
    func testASlowFirstListShowsSavedSessionsAfterTheWait() async throws {
        let pair = makePasswordBackedServer()
        let saved = SavedWorkspace(serverID: pair.server.id, sessionName: "init")
        let discoverer = SuspendingTmuxSessionDiscoverer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [saved],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        func shown() -> Bool {
            SessionReconciliation.includesSavedWorkspace(saved, discoveries: harness.model.sessionDiscoveries)
        }

        await harness.model.load()
        await discoverer.waitForCall()
        XCTAssertFalse(shown())
        let wait = Double(VoiceMuxRootModel.firstSessionListWait.components.seconds)
        let didShow = await waitUntil(timeout: wait + 3) { shown() }
        XCTAssertTrue(didShow)
        XCTAssertEqual(harness.model.sessionDiscovery(for: pair.server.id).tmux.phase, .loading)
        await discoverer.resumeAll(with: [])
        let didList = await waitUntil { harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .loaded }
        XCTAssertTrue(didList)
        XCTAssertFalse(shown(), "a list that came without the session hides it")
    }

    /// A server whose first list fails (offline, unreachable) shows its saved sessions, so they can still be tried.
    func testLaunchShowsSavedSessionsWhenTheServersFirstListFails() async throws {
        let pair = makePasswordBackedServer()
        let saved = SavedWorkspace(serverID: pair.server.id, sessionName: "init")
        let discoverer = RecordingTmuxSessionDiscoverer(results: [.failure(URLError(.cannotConnectToHost))])
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [saved],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)

        await harness.model.load()
        let didFail = await waitUntil { harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .failed }
        XCTAssertTrue(didFail)
        XCTAssertTrue(
            SessionReconciliation.includesSavedWorkspace(saved, discoveries: harness.model.sessionDiscoveries)
        )
    }

    func testLaunchDiscoveryStartsForEverySavedServer() async throws {
        let first = makePasswordBackedServer()
        let second = makePasswordBackedServer()
        let discoverer = RecordingTmuxSessionDiscoverer(
            results: [
                .success(["first"]),
                .success(["second"]),
            ]
        )
        let harness = makeRootModelHarness(
            servers: [first.server, second.server],
            identities: [first.identity, second.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("first-secret", for: first.server.id)
        try await harness.credentialHelper.savePassword("second-secret", for: second.server.id)

        await harness.model.load()

        let didDiscoverBoth = await waitUntil {
            harness.model.sessionDiscovery(for: first.server.id).tmux.phase == .loaded
                && harness.model.sessionDiscovery(for: second.server.id).tmux.phase == .loaded
        }
        XCTAssertTrue(didDiscoverBoth)
        let discoveredServerIDs = Set(await discoverer.targets().map(\.server.id))
        XCTAssertEqual(discoveredServerIDs, [first.server.id, second.server.id])
    }

    func testDiscoveryHostKeyChallengeCanBeTrustedAndRetried() async throws {
        let pair = makePasswordBackedServer()
        let challenge = makeHostKeyChallenge(
            serverID: pair.server.id,
            host: pair.server.host
        )
        let discoverer = RecordingTmuxSessionDiscoverer(
            results: [
                .failure(TrustedHostStoreError.hostKeyTrustRequired(challenge)),
                .success(["main", "ops"]),
            ]
        )
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)

        await harness.model.load()

        let didRequireTrust = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.hostKeyChallenge
                == challenge
        }
        XCTAssertTrue(didRequireTrust)

        harness.model.trustSessionDiscoveryHostKey(challenge)

        let didRetry = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux
                == SessionDiscoveryState.idle.finishingRefresh(with: tmuxListing(["main", "ops"]))
        }
        XCTAssertTrue(didRetry)
        let discoveryCount = await discoverer.targets().count
        XCTAssertEqual(discoveryCount, 2)
    }

    /// A trust tapped the moment the challenge shows, before the refresh that found it has wound down, still
    /// retries: the refresh is done once its result is published.
    func testATrustAsSoonAsTheChallengeShowsRetries() async throws {
        let pair = makePasswordBackedServer()
        let challenge = makeHostKeyChallenge(serverID: pair.server.id, host: pair.server.host)
        let discoverer = RecordingTmuxSessionDiscoverer(results: [
            .failure(TrustedHostStoreError.hostKeyTrustRequired(challenge)),
            .success(["main", "ops"]),
        ])
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in try await discoverer.discover(target) }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        var trusted = false
        // Each change is told on the main turn after it lands, the first the sheet could be tapped.
        let tapper = ObservedChanges({ harness.model.sessionDiscoveries }) { [weak model = harness.model] _ in
            guard let model, !trusted, model.sessionDiscovery(for: pair.server.id).tmux.hostKeyChallenge == challenge else {
                return
            }
            trusted = true
            model.trustSessionDiscoveryHostKey(challenge)
        }
        defer { tapper.cancel() }

        await harness.model.load()

        let didRetry = await waitUntil(timeout: 5) {
            harness.model.sessionDiscovery(for: pair.server.id).tmux
                == SessionDiscoveryState.idle.finishingRefresh(with: tmuxListing(["main", "ops"]))
        }
        XCTAssertTrue(trusted)
        let discoveryCount = await discoverer.targets().count
        XCTAssertTrue(didRetry, "discovered \(discoveryCount) times")
        XCTAssertEqual(discoveryCount, 2)
    }

    func testDiscoveryRefreshRetainsLastSuccessfulSnapshotOnFailure() {
        let loaded = SessionDiscoveryState.idle.finishingRefresh(with: tmuxListing(["main"]))

        let loading = loaded.startingRefresh()
        let failed = loading.failingRefresh()

        XCTAssertEqual(loading.sessionNames, ["main"])
        XCTAssertEqual(failed.sessionNames, ["main"])
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertEqual(
            failed.confirmingExistingSession(named: "new").sessionNames,
            ["main", "new"]
        )
    }

    /// With a path set in Edit Server, nothing that can run there is that path's problem, not a missing tmux.
    func testNothingAtThePathSetIsThatPathsProblem() async throws {
        let pair = makePasswordBackedServer()
        var server = pair.server
        server.tmuxExecutablePath = "/opt/tools/tmux"
        let harness = makeRootModelHarness(
            servers: [server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { _, _, _ in throw RemoteProgramFailure.notFound }
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()

        let didFinish = await waitUntil {
            harness.model.sessionDiscovery(for: server.id).tmux.phase == .failed
        }
        XCTAssertTrue(didFinish)
        XCTAssertEqual(
            harness.model.discoveryNotices(for: server.id).backendProblems[.tmux],
            .notAtPath("/opt/tools/tmux")
        )
    }

    /// A server that couldn't be checked says why: nothing answered, the phone was offline, or the credentials
    /// were turned down; the server page offers the fix for each.
    func testAFailedCheckNamesItsCause() async throws {
        let cases: [(@Sendable () -> any Error, Bool, ServerCheckFailure)] = [
            ({ ChannelError.connectTimeout(.seconds(10)) }, true, .unreachable),
            ({ ChannelError.connectTimeout(.seconds(10)) }, false, .offline),
            ({ SSHClientError.allAuthenticationOptionsFailed }, true, .authentication),
            ({ URLError(.badServerResponse) }, true, .other),
        ]
        for (error, isUsable, expected) in cases {
            let pair = makePasswordBackedServer()
            let harness = makeRootModelHarness(
                servers: [pair.server],
                identities: [pair.identity],
                networkPath: TestNetworkPath(isUsable: isUsable),
                tmuxSessionDiscoverer: { _, _, _ in throw error() }
            )
            try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
            let store = VoiceMuxLogger.shared.store
            store.clear()
            await harness.model.load()

            let didFail = await waitUntil {
                harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .failed
            }
            XCTAssertTrue(didFail, "\(expected)")
            let notices = harness.model.discoveryNotices(for: pair.server.id)
            XCTAssertTrue(notices.checkFailed, "\(expected)")
            XCTAssertEqual(notices.checkFailure, expected)
            store.flush()
            let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            XCTAssertTrue(log.contains("discovery.failed"), log)
            XCTAssertTrue(log.contains("cause=\(expected)"), log)
        }
    }

    /// Opening a session and adding a server log what happened by the server's id: never its host, address, user
    /// name or display name (often the host itself), in the log or in Export Logs' list of open sessions.
    func testConnectingAndAddingAServerLogNoHostUserOrName() async throws {
        let pair = makePasswordBackedServer(displayName: "build-box.tail1234.ts.net", host: "100.64.1.2", username: "kyle-user")
        let workspace = SavedWorkspace(serverID: pair.server.id, sessionName: "main")
        let log = TestLogSink()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [workspace],
            identities: [pair.identity],
            logger: log.logger
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        XCTAssertEqual(harness.model.activeSessions.map(\.id), [workspace.id])

        harness.model.beginNewServer()
        harness.model.updateDraft { draft in
            draft.displayName = "lab.example.net"
            draft.host = "10.20.30.40"
            draft.port = "2222"
            draft.username = "second-user"
            draft.password = "demo-password"
        }
        let added = await harness.model.saveAndConnect()
        XCTAssertNotNil(added)

        XCTAssertFalse(log.lines("auth.resolved").isEmpty, "\(log.lines)")
        XCTAssertEqual(log.lines("server.added").count, 1, "\(log.lines)")
        XCTAssertTrue(log.lines("server.added")[0].contains(" port=2222"), "\(log.lines)")
        let text = log.lines.joined(separator: "\n") + "\n" + harness.model.logExportSessionLines().joined(separator: "\n")
        for secret in ["build-box", "100.64.1.2", "kyle-user", "lab.example.net", "10.20.30.40", "second-user"] {
            XCTAssertFalse(text.contains(secret), "\(secret) in \(text)")
        }
        XCTAssertTrue(text.contains(pair.server.id.uuidString), text)
    }

    func testInteractiveConnectionCancelsDiscoveryForItsServer() async throws {
        let pair = makePasswordBackedServer()
        let workspace = SavedWorkspace(serverID: pair.server.id, sessionName: "main")
        let discoverer = SuspendingTmuxSessionDiscoverer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [workspace],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()
        await discoverer.waitForCall()

        await harness.model.connect(to: workspace.id)

        XCTAssertEqual(harness.model.activeSessions.map(\.id), [workspace.id])
        XCTAssertEqual(harness.model.sessionDiscovery(for: pair.server.id).tmux, .idle)
        await discoverer.resumeAll(with: ["late"])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(harness.model.sessionDiscovery(for: pair.server.id).tmux, .idle)
    }

    /// Home's first lists are what the user waits for at launch: the refresh runs at user-initiated priority, so a
    /// background warm-up (dictation's model loading as the app becomes active) can't hold it back, as it did by
    /// 700 ms on a phone in Low Power Mode at utility priority.
    func testALaunchSessionRefreshRunsAtUserInitiatedPriority() async throws {
        let pair = makePasswordBackedServer()
        let priorities = PriorityRecorder()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { _, _, _ in
                await priorities.record(Task.currentPriority)
                return ["main"]
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()
        let listed = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.sessionNames == ["main"]
        }
        XCTAssertTrue(listed)
        let recorded = await priorities.values
        XCTAssertEqual(recorded, [.userInitiated], "Home's launch refresh ran below user-initiated priority")
    }

    private actor PriorityRecorder {
        private(set) var values: [TaskPriority] = []
        func record(_ priority: TaskPriority) { values.append(priority) }
    }

    func testRefreshTmuxSessionsKeepsFailureLocalAndCoalescesDuplicateRequests() async throws {
        enum DiscoveryFailure: LocalizedError {
            case unavailable

            var errorDescription: String? { "tmux is unavailable" }
        }

        let pair = makePasswordBackedServer()
        let discoverer = RecordingTmuxSessionDiscoverer(
            results: [
                .failure(DiscoveryFailure.unavailable),
                .success(["main"]),
            ]
        )
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        let didFailLocally = await waitUntil {
            if case .failed = harness.model
                .sessionDiscovery(for: pair.server.id).tmux.phase {
                return true
            }
            return false
        }
        XCTAssertTrue(didFailLocally)

        let discoveryCount = await discoverer.targets().count
        XCTAssertEqual(discoveryCount, 1)
        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)

        // The failed refresh publishes its result before it ends, so a retry is asked for until one starts.
        let didStartRetry = await waitUntil {
            harness.model.refreshSessions(for: pair.server.id)
            return harness.model.sessionDiscovery(for: pair.server.id).isLoading
        }
        XCTAssertTrue(didStartRetry)
        harness.model.refreshSessions(for: pair.server.id)
        let didRetry = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.sessionNames == ["main"]
        }
        XCTAssertTrue(didRetry)
        let retryCount = await discoverer.targets().count
        XCTAssertEqual(retryCount, 2)
    }

    /// tmux saying the server's sessions changed (a session made or killed by anyone) lists them again: once for a
    /// burst, after it settles.
    func testABurstOfSessionsChangedListsTheSessionsOnceAfterItSettles() async throws {
        let pair = makePasswordBackedServer()
        let discoverer = RecordingTmuxSessionDiscoverer(results: [.success(["main"]), .success(["main", "other"])])
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()
        let listed = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.sessionNames == ["main"]
                && !harness.model.sessionDiscovery(for: pair.server.id).isLoading
        }
        XCTAssertTrue(listed)

        for _ in 0..<5 { harness.model.tmuxSessionsChanged(serverID: pair.server.id) }
        let countDuringBurst = await discoverer.targets().count
        XCTAssertEqual(countDuringBurst, 1, "listed before the burst settled")

        let relisted = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.sessionNames == ["main", "other"]
        }
        XCTAssertTrue(relisted, "the new session wasn't listed")
        try await Task.sleep(for: VoiceMuxRootModel.sessionsChangedSettle * 3)
        let countAfter = await discoverer.targets().count
        XCTAssertEqual(countAfter, 2, "a burst listed the sessions more than once")
    }

    /// A session renamed from the menu reattaches by its new name: its saved workspace and the open session's target
    /// both take it.
    func testRecordRenamedSessionSavesTheNewNameToItsWorkspace() async throws {
        let pair = makePasswordBackedServer()
        let workspace = SavedWorkspace(serverID: pair.server.id, sessionName: "main")
        let harness = makeRootModelHarness(
            servers: [pair.server], workspaces: [workspace], identities: [pair.identity]
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        XCTAssertNotNil(harness.model.activeSessions.first { $0.id == workspace.id })

        await harness.model.recordRenamedSession(workspace.id, to: "renamed")

        XCTAssertEqual(harness.model.library.workspace(id: workspace.id)?.sessionName, "renamed")
        XCTAssertEqual(
            harness.model.activeSessions.first { $0.id == workspace.id }?.target.workspace.sessionName, "renamed"
        )
        let saved = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(saved.workspace(id: workspace.id)?.sessionName, "renamed")
    }

    func testConnectedRuntimeRetriesFailedDiscoveryForItsServer() async throws {
        enum DiscoveryFailure: Error {
            case unavailable
        }

        let pair = makePasswordBackedServer()
        let workspace = SavedWorkspace(serverID: pair.server.id, sessionName: "main")
        let discoverer = RecordingTmuxSessionDiscoverer(
            results: [
                .failure(DiscoveryFailure.unavailable),
                .success(["main", "ops"]),
            ]
        )
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [workspace],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        let didFail = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .failed
        }
        XCTAssertTrue(didFail)

        await harness.model.connect(to: workspace.id)
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        _ = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .connected,
                source: .readiness
            )
        )

        let didRetry = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.sessionNames
                == ["main", "ops"]
        }
        XCTAssertTrue(didRetry)
        let discoveryCount = await discoverer.targets().count
        XCTAssertEqual(discoveryCount, 2)
    }

    /// Going to the background cancels a server's first check; returning to the app checks the server again, so the
    /// server page doesn't wait on a check nothing runs.
    func testReturningToTheAppResumesACheckTheBackgroundCutShort() async throws {
        let pair = makePasswordBackedServer()
        let tmuxDiscoverer = FirstSuspendingTmuxSessionDiscoverer(laterNames: ["main"])
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                await tmuxDiscoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()
        await tmuxDiscoverer.waitForFirstCall()

        harness.model.handleAppLifecyclePhase(.background)
        XCTAssertEqual(harness.model.sessionDiscovery(for: pair.server.id).tmux, .idle)

        harness.model.handleAppLifecyclePhase(.active)
        let resumed = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.sessionNames == ["main"]
        }
        XCTAssertTrue(resumed)
        await tmuxDiscoverer.resumeFirst(with: [])
    }

    /// A connection can die without a word while the app is suspended; returning to the app checks every connection
    /// once, and an activation without a trip to the background (a notification pulled down) doesn't.
    func testReturningFromTheBackgroundChecksConnectionsOnce() async throws {
        let reasons = NIOLockedValueBox<[String]>([])
        let harness = makeRootModelHarness(sshConnectionChecker: { reason, _ in
            reasons.withLockedValue { $0.append(reason) }
        })
        await harness.model.load()

        harness.model.handleAppLifecyclePhase(.inactive)
        harness.model.handleAppLifecyclePhase(.active)
        harness.model.handleAppLifecyclePhase(.background)
        harness.model.handleAppLifecyclePhase(.inactive)
        harness.model.handleAppLifecyclePhase(.active)
        harness.model.handleAppLifecyclePhase(.active)

        let checked = await waitUntil { reasons.withLockedValue { $0 } == ["foreground"] }
        XCTAssertTrue(checked, "checks: \(reasons.withLockedValue { $0 })")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reasons.withLockedValue { $0 }, ["foreground"])
    }

    /// Offline, a check would end connections that might survive the outage, so returning to the app waits for the
    /// network; the network coming back (a usable path change) runs the check.
    func testReturningOfflineChecksConnectionsWhenTheNetworkComesBack() async throws {
        let reasons = NIOLockedValueBox<[String]>([])
        let networkPath = TestNetworkPath(isUsable: false)
        let harness = makeRootModelHarness(
            sshConnectionChecker: { reason, _ in reasons.withLockedValue { $0.append(reason) } },
            networkPath: networkPath
        )
        await harness.model.load()

        harness.model.handleAppLifecyclePhase(.background)
        harness.model.handleAppLifecyclePhase(.active)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reasons.withLockedValue { $0 }, [])

        networkPath.becomeUsable()
        let checked = await waitUntil { reasons.withLockedValue { $0 } == ["network"] }
        XCTAssertTrue(checked, "checks: \(reasons.withLockedValue { $0 })")
    }

    func testDeletedServerRejectsStaleTmuxRefreshResult() async throws {
        let pair = makePasswordBackedServer()
        let discoverer = SuspendingTmuxSessionDiscoverer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        await discoverer.waitForCall()
        await harness.model.deleteServer(pair.server.id)
        await discoverer.resumeAll(with: ["late"])
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertNil(harness.model.library.server(id: pair.server.id))
        XCTAssertNil(harness.model.library.workspaces.first { $0.sessionName == "late" })
        XCTAssertEqual(harness.model.sessionDiscovery(for: pair.server.id).tmux, .idle)
    }

    func testDeletingAServerDeletesItsTmuxConfigCache() async throws {
        let pair = makePasswordBackedServer()
        let other = makePasswordBackedServer()
        let cache = InMemoryTmuxConfigCacheStore()
        let entry = TmuxConfigCacheEntry(options: ["@voicemux-theme": "dark"], readAt: Date(timeIntervalSince1970: 1))
        await cache.save(entry, serverID: pair.server.id)
        await cache.save(entry, serverID: other.server.id)
        let harness = makeRootModelHarness(
            servers: [pair.server, other.server],
            identities: [pair.identity, other.identity],
            tmuxConfigCache: cache
        )
        await harness.model.load()

        await harness.model.deleteServer(pair.server.id)

        let deleted = await cache.load(serverID: pair.server.id)
        let kept = await cache.load(serverID: other.server.id)
        XCTAssertNil(deleted)
        XCTAssertEqual(kept, entry)
    }

    func testDeletingAServerDeletesItsComposerDrafts() async throws {
        let pair = makePasswordBackedServer()
        let other = makePasswordBackedServer()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RootModelComposerDrafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = ComposerDraftStore(directory: directory)
        let tmux = TmuxServerIdentity(serverPID: 1, sessionID: 1, sessionCreated: 1)
        let deletedKey = ComposerDraftKey(serverID: pair.server.id, sessionName: "main", tmuxServer: tmux, pane: 0)
        let keptKey = ComposerDraftKey(serverID: other.server.id, sessionName: "main", tmuxServer: tmux, pane: 0)
        drafts.save("on the deleted server", for: deletedKey)
        drafts.save("on the other server", for: keptKey)
        let harness = makeRootModelHarness(
            servers: [pair.server, other.server],
            identities: [pair.identity, other.identity],
            composerDraftStore: drafts
        )
        await harness.model.load()

        await harness.model.deleteServer(pair.server.id)
        harness.model.composerDrafts?.waitForWrites()

        XCTAssertNil(drafts.load(deletedKey))
        XCTAssertEqual(drafts.load(keptKey), "on the other server")
    }

    /// The root model follows the focused pane: text typed in one pane is kept for it, even when another pane is
    /// focused before the pause after which a draft is saved; the other pane shows an empty composer and keeps
    /// nothing, and focusing the first pane again brings its text back.
    func testADraftTypedInOnePaneIsKeptForItWhenAnotherIsFocusedBeforeTheSave() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let main = SavedWorkspace(serverID: server.id, sessionName: "main")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RootModelComposerDrafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = ComposerDraftStore(directory: directory)
        let identity = TmuxServerIdentity(serverPID: 77, sessionID: 2, sessionCreated: 1_765_000_000)
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [main],
            transportFactory: { _, _, _ in
                DeterministicTmuxControlTransport(
                    chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()], serverIdentity: identity
                )
            },
            composerDraftStore: drafts
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: main.id)
        let persistence = try XCTUnwrap(harness.model.composerDrafts)
        let followed = await waitUntil(timeout: 5) { persistence.currentKey != nil }
        let first = try XCTUnwrap(persistence.currentKey, "no pane was followed")
        XCTAssertTrue(followed)
        XCTAssertEqual(first.serverID, server.id)
        XCTAssertEqual(first.tmuxServer, identity)

        harness.model.composer.draft = "typed in the first pane"
        // Another pane in the same window takes the focus, before the save's pause.
        let active = try XCTUnwrap(harness.model.activeSessions.first)
        let tmux = try XCTUnwrap(harness.model.terminalRuntime(for: active).tmuxModel.session)
        let topology = try XCTUnwrap(tmux.topology)
        let pane = try XCTUnwrap(topology.panes.first { $0.id == first.pane })
        let otherPane: TmuxPaneID = 7
        let other = TmuxSessionController.PaneInfo(
            id: otherPane, windowID: pane.windowID, x: pane.x, y: pane.y, width: pane.width, height: pane.height,
            currentCommand: pane.currentCommand, currentPath: pane.currentPath, phase: pane.phase
        )
        tmux.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: topology.sessionName,
            windows: topology.windows.map { window in
                TmuxSessionController.WindowInfo(
                    id: window.id, name: window.name, active: window.active, zoomed: window.zoomed,
                    width: window.width, height: window.height,
                    activePaneID: window.id == pane.windowID ? otherPane : window.activePaneID
                )
            },
            panes: topology.panes + [other],
            activeWindowID: topology.activeWindowID
        ))
        let moved = await waitUntil(timeout: 5) { persistence.currentKey?.pane == otherPane }
        XCTAssertTrue(moved, "the focus change wasn't followed")
        persistence.waitForWrites()

        XCTAssertEqual(drafts.load(first), "typed in the first pane")
        XCTAssertEqual(harness.model.composer.draft, "", "the first pane's text followed to the other pane")
        let second = ComposerDraftKey(
            serverID: server.id, sessionName: topology.sessionName, tmuxServer: identity, pane: otherPane
        )
        XCTAssertNil(drafts.load(second))

        tmux.handleTopology(topology)
        let back = await waitUntil(timeout: 5) { persistence.currentKey == first }
        XCTAssertTrue(back, "the focus going back wasn't followed")
        XCTAssertEqual(harness.model.composer.draft, "typed in the first pane")
        persistence.waitForWrites()
        XCTAssertNil(drafts.load(second))
    }

    /// A session renamed from the menu keeps its half-typed draft: the live key takes the new name with the topology,
    /// and a relaunch into the session under that name brings the draft back.
    func testADraftFollowsItsSessionThroughARenameAndARelaunch() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let main = SavedWorkspace(serverID: server.id, sessionName: "main")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RootModelComposerDrafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = ComposerDraftStore(directory: directory)
        let identity = TmuxServerIdentity(serverPID: 77, sessionID: 2, sessionCreated: 1_765_000_000)
        func harness(_ workspace: SavedWorkspace) -> VoiceMuxRootModelHarness {
            makeRootModelHarness(
                servers: [server],
                workspaces: [workspace],
                transportFactory: { _, _, _ in
                    DeterministicTmuxControlTransport(
                        chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript(sessionName: workspace.sessionName)],
                        serverIdentity: identity
                    )
                },
                composerDraftStore: drafts
            )
        }

        let first = harness(main)
        try await first.credentialHelper.savePassword("demo-password", for: server.id)
        await first.model.load()
        await first.model.connect(to: main.id)
        let persistence = try XCTUnwrap(first.model.composerDrafts)
        let followed = await waitUntil(timeout: 5) { persistence.currentKey != nil }
        XCTAssertTrue(followed)
        first.model.composer.draft = "half typed before the rename"

        // The controller republishes its topology under the name tmux gave the session.
        let active = try XCTUnwrap(first.model.activeSessions.first)
        let tmux = try XCTUnwrap(first.model.terminalRuntime(for: active).tmuxModel.session)
        // Once the attach is done, so its last topology, which still says the old name, doesn't follow this one.
        let attached = await waitUntil(timeout: 5) { !tmux.livePaneIDs.isEmpty }
        XCTAssertTrue(attached)
        let topology = try XCTUnwrap(tmux.topology)
        tmux.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "work", windows: topology.windows, panes: topology.panes, activeWindowID: topology.activeWindowID
        ))
        await first.model.recordRenamedSession(main.id, to: "work")
        let renamed = await waitUntil(timeout: 5) { persistence.currentKey?.sessionName == "work" }
        XCTAssertTrue(renamed, "the draft's key kept the old name")
        XCTAssertEqual(first.model.composer.draft, "half typed before the rename")
        persistence.flush()

        var work = main
        work.sessionName = "work"
        let second = harness(work)
        try await second.credentialHelper.savePassword("demo-password", for: server.id)
        await second.model.load()
        await second.model.connect(to: work.id)
        let restored = await waitUntil(timeout: 5) { second.model.composer.draft == "half typed before the rename" }
        XCTAssertTrue(restored, "the draft didn't come back under the new name")
    }

    /// The focused pane closes and focus moves to another: what was typed in it stays in the composer.
    func testTextOfAClosedPaneStaysInTheComposer() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let main = SavedWorkspace(serverID: server.id, sessionName: "main")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RootModelComposerDrafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = ComposerDraftStore(directory: directory)
        let identity = TmuxServerIdentity(serverPID: 77, sessionID: 2, sessionCreated: 1_765_000_000)
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [main],
            transportFactory: { _, _, _ in
                DeterministicTmuxControlTransport(
                    chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()], serverIdentity: identity
                )
            },
            composerDraftStore: drafts
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: main.id)
        let persistence = try XCTUnwrap(harness.model.composerDrafts)
        let followed = await waitUntil(timeout: 5) { persistence.currentKey != nil }
        XCTAssertTrue(followed)
        let first = try XCTUnwrap(persistence.currentKey)
        harness.model.composer.draft = "typed in a pane that closes"

        let active = try XCTUnwrap(harness.model.activeSessions.first)
        let tmux = try XCTUnwrap(harness.model.terminalRuntime(for: active).tmuxModel.session)
        let topology = try XCTUnwrap(tmux.topology)
        let pane = try XCTUnwrap(topology.panes.first { $0.id == first.pane })
        let otherPane: TmuxPaneID = 7
        let other = TmuxSessionController.PaneInfo(
            id: otherPane, windowID: pane.windowID, x: pane.x, y: pane.y, width: pane.width, height: pane.height,
            currentCommand: pane.currentCommand, currentPath: pane.currentPath, phase: pane.phase
        )
        // The pane is gone and another takes its place in the window.
        tmux.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: topology.sessionName,
            windows: topology.windows.map { window in
                TmuxSessionController.WindowInfo(
                    id: window.id, name: window.name, active: window.active, zoomed: window.zoomed,
                    width: window.width, height: window.height,
                    activePaneID: window.id == pane.windowID ? otherPane : window.activePaneID
                )
            },
            panes: topology.panes.filter { $0.id != first.pane } + [other],
            activeWindowID: topology.activeWindowID
        ))
        let moved = await waitUntil(timeout: 5) { persistence.currentKey?.pane == otherPane }
        XCTAssertTrue(moved, "the focus change wasn't followed")
        XCTAssertEqual(harness.model.composer.draft, "typed in a pane that closes")
    }

    func testConnectionSetupFormDisablesTextInputDuringAction() async {
        let view = connectionSetupForm(
            draft: TmuxConnectionDraft(),
            isActionInProgress: true,
            isClosing: false
        )
        let hostingController = UIHostingController(rootView: view)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = hostingController
        window.makeKeyAndVisible()
        hostingController.view.frame = window.bounds
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        hostingController.view.setNeedsLayout()
        hostingController.view.layoutIfNeeded()

        let didLoadTextFields = await waitUntil {
            !descendants(
                of: hostingController.view,
                matching: UITextField.self
            ).isEmpty
        }
        XCTAssertTrue(didLoadTextFields)
        let textFields = descendants(
            of: hostingController.view,
            matching: UITextField.self
        )
        XCTAssertTrue(textFields.allSatisfy { !$0.isEnabled })
    }

    func testClosingConnectionSetupFormEmptiesSecureFields() async {
        var passwordDraft = TmuxConnectionDraft()
        passwordDraft.password = "secret"
        var passphraseDraft = TmuxConnectionDraft()
        passphraseDraft.authenticationKind = .privateKey
        passphraseDraft.privateKeyPassphrase = "secret"

        for draft in [passwordDraft, passphraseDraft] {
            await assertClosingFormEmptiesSecureField(draft: draft)
        }
    }

    private func assertClosingFormEmptiesSecureField(
        draft: TmuxConnectionDraft,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let hostingController = UIHostingController(
            rootView: connectionSetupForm(
                draft: draft,
                isActionInProgress: false,
                isClosing: false
            )
        )
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = hostingController
        window.makeKeyAndVisible()
        hostingController.view.frame = window.bounds
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let secureField = {
            self.descendants(of: hostingController.view, matching: UITextField.self)
                .first { $0.isSecureTextEntry }
        }

        hostingController.view.layoutIfNeeded()
        let showsSecret = await waitUntil { secureField()?.text == "secret" }
        XCTAssertTrue(showsSecret, file: file, line: line)

        hostingController.rootView = connectionSetupForm(
            draft: draft,
            isActionInProgress: false,
            isClosing: true
        )
        hostingController.view.layoutIfNeeded()
        let emptied = await waitUntil { secureField()?.text?.isEmpty == true }
        XCTAssertTrue(emptied, file: file, line: line)
        XCTAssertEqual(secureField()?.placeholder ?? "", "", file: file, line: line)
    }

    private func connectionSetupForm(
        draft: TmuxConnectionDraft,
        isActionInProgress: Bool,
        isClosing: Bool
    ) -> some View {
        NavigationStack {
            ConnectionSetupView(
                draft: draft,
                validation: .empty,
                mode: .newServer,
                setupSessionID: UUID(),
                isActionInProgress: isActionInProgress,
                showsServerSummaryForNewSession: false,
                backendProblems: [:],
                foundExecutables: [:],
                opensAdvanced: false,
                isClosing: isClosing,
                onChange: { _ in },
                onConnect: {},
                publicKeyInstallTarget: { _ in throw CancellationError() },
                preflightPublicKeyInstallation: { _ in .passwordRequired },
                appendPublicKey: { _, _ in },
                verifyPublicKeyInstallation: { _ in },
                trustSetupHostKey: { _ in }
            )
        }
    }

    func testInstallTargetUsesDraftStableIDAndNormalizedEndpoint() throws {
        let harness = makeRootModelHarness()
        var draft = makePublicKeyInstallDraft()
        draft.host = " \nserver.example.test\t "
        draft.port = "2222"
        draft.username = "\t voicemux \n"
        draft.privateKeyPassphrase = "key passphrase"
        let inspection = try SSHPrivateKeyInspector.inspect(draft.privateKeyPEM)

        let target = try harness.model.publicKeyInstallTarget(for: draft)

        XCTAssertEqual(
            target,
            SSHPublicKeyInstallTarget(
                serverID: draft.serverID,
                host: "server.example.test",
                port: 2222,
                username: "voicemux",
                privateKey: SSHPrivateKeyCredential(
                    privateKeyPEM: inspection.normalizedPEM,
                    passphrase: "key passphrase"
                ),
                publicKeyLine: inspection.publicKeyLine
            )
        )
    }

    func testInstallTargetIgnoresDisplayNameSessionAndTmuxValidation() throws {
        let harness = makeRootModelHarness()
        var draft = makePublicKeyInstallDraft()
        draft.displayName = ""
        draft.tmuxExecutablePath = "relative/tmux"
        draft.authenticationKind = .password
        draft.password = ""
        draft.sessionName = ""

        let target = try harness.model.publicKeyInstallTarget(for: draft)

        XCTAssertEqual(target.serverID, draft.serverID)
        XCTAssertEqual(target.host, draft.host)
        XCTAssertEqual(target.port, 22)
        XCTAssertEqual(target.username, draft.username)
    }

    func testInstallTargetRejectsMissingEndpointOrInvalidKey() {
        let harness = makeRootModelHarness()

        assertPublicKeyInstallTargetError(.invalidHost, model: harness.model) {
            $0.host = " \n "
        }
        assertPublicKeyInstallTargetError(.invalidPort, model: harness.model) {
            $0.port = "0"
        }
        assertPublicKeyInstallTargetError(.invalidPort, model: harness.model) {
            $0.port = "65536"
        }
        assertPublicKeyInstallTargetError(.invalidPort, model: harness.model) {
            $0.port = "ssh"
        }
        assertPublicKeyInstallTargetError(.invalidUsername, model: harness.model) {
            $0.username = "\t"
        }
        assertPublicKeyInstallTargetError(.invalidPrivateKey, model: harness.model) {
            $0.privateKeyPEM = "not an OpenSSH private key"
        }
    }

    func testPreflightPassesTargetToInstaller() async throws {
        let recorder = RootModelPublicKeyInstallerRecorder(
            results: [.success(VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(), stderr: Data()))]
        )
        let harness = makeRootModelHarness(publicKeyInstaller: makePublicKeyInstaller(recorder: recorder))
        let draft = makePublicKeyInstallDraft()
        let expectedTarget = try harness.model.publicKeyInstallTarget(for: draft)
        harness.model.beginNewServer()
        let stateBefore = harness.model.state

        let outcome = try await harness.model.preflightPublicKeyInstallation(
            draft,
            setupSessionID: harness.model.setupSessionID
        )

        let recordedTargets = await recorder.recordedTargets()
        XCTAssertEqual(outcome, .alreadyInstalled)
        XCTAssertEqual(recordedTargets, [expectedTarget])
        XCTAssertEqual(harness.model.state, stateBefore)
    }

    func testAppendDoesNotWritePasswordToDraftOrCredentialStore() async throws {
        let recorder = RootModelPublicKeyInstallerRecorder(
            results: [.success(VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(), stderr: Data()))]
        )
        let harness = makeRootModelHarness(publicKeyInstaller: makePublicKeyInstaller(recorder: recorder))
        var draft = makePublicKeyInstallDraft()
        draft.password = "normal connection password"
        harness.model.beginNewServer()
        harness.model.updateDraft { setupDraft in
            setupDraft = draft
        }
        let stateBefore = harness.model.state

        try await harness.model.appendPublicKey(
            draft,
            password: "one-use setup password",
            setupSessionID: harness.model.setupSessionID
        )

        let storedCredentials = await harness.credentialStore.credentialsSnapshot()
        let installerCredentials = await recorder.recordedCredentials()
        XCTAssertEqual(harness.model.state, stateBefore)
        XCTAssertTrue(storedCredentials.isEmpty)
        XCTAssertEqual(installerCredentials, [.password("one-use setup password")])
    }

    func testVerifyPassesExactTargetToInstaller() async throws {
        let recorder = RootModelPublicKeyInstallerRecorder(
            results: [.success(VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(), stderr: Data()))]
        )
        let harness = makeRootModelHarness(publicKeyInstaller: makePublicKeyInstaller(recorder: recorder))
        let draft = makePublicKeyInstallDraft()
        let expectedTarget = try harness.model.publicKeyInstallTarget(for: draft)
        harness.model.beginNewServer()
        let stateBefore = harness.model.state

        try await harness.model.verifyPublicKeyInstallation(
            draft,
            setupSessionID: harness.model.setupSessionID
        )

        let recordedTargets = await recorder.recordedTargets()
        let recordedCredentials = await recorder.recordedCredentials()
        XCTAssertEqual(recordedTargets, [expectedTarget])
        XCTAssertEqual(recordedCredentials, [.privateKey(expectedTarget.privateKey)])
        XCTAssertEqual(harness.model.state, stateBefore)
    }

    func testSetupHasChangesOnlyWhileTheDraftDiffersFromItsStart() {
        let harness = makeRootModelHarness()
        harness.model.beginNewServer()
        XCTAssertEqual(harness.model.connectionSetup?.hasChanges, false)

        harness.model.updateDraft { $0.displayName = "studio" }
        XCTAssertEqual(harness.model.connectionSetup?.hasChanges, true)

        harness.model.updateDraft { $0.displayName = "" }
        XCTAssertEqual(harness.model.connectionSetup?.hasChanges, false)
    }

    func testTrustSetupHostKeyStoresChallengeForDraftServerID() throws {
        let harness = makeRootModelHarness()
        harness.model.beginNewServer()
        let draft = try setupDraft(from: harness.model)
        let challenge = makeHostKeyChallenge(serverID: draft.serverID, host: "setup.example.test")

        try harness.model.trustSetupHostKey(
            challenge,
            setupSessionID: harness.model.setupSessionID
        )

        let identities = try loadTrustedHostIdentities(root: harness.trustedHostRoot)
        XCTAssertEqual(identities.count, 1)
        XCTAssertEqual(identities[0].serverID, draft.serverID)
        XCTAssertEqual(identities[0].host, challenge.host)
        XCTAssertEqual(identities[0].keyType, challenge.receivedKeyType)
        XCTAssertEqual(identities[0].openSSHPublicKey, challenge.receivedOpenSSHPublicKey)
    }

    func testCancelNewServerRemovesProvisionalTrust() async throws {
        let harness = makeRootModelHarness()
        await harness.model.load()
        harness.model.beginNewServer()
        let draft = try setupDraft(from: harness.model)
        try harness.model.trustSetupHostKey(
            makeHostKeyChallenge(serverID: draft.serverID, host: "setup.example.test"),
            setupSessionID: harness.model.setupSessionID
        )

        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(try loadTrustedHostIdentities(root: harness.trustedHostRoot), [])
    }

    func testNewServerRejectsCallbacksFromCancelledSetupSession() async throws {
        let recorder = RootModelPublicKeyInstallerRecorder(
            results: [.success(VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(), stderr: Data()))]
        )
        let harness = makeRootModelHarness(
            publicKeyInstaller: makePublicKeyInstaller(recorder: recorder)
        )
        await harness.model.load()
        harness.model.beginNewServer()
        let serverID = try setupDraft(from: harness.model).serverID
        let generatedKey = SSHPrivateKeyInspector.generateEd25519()
        var draft = TmuxConnectionDraft(serverID: serverID)
        draft.host = "server.example.test"
        draft.port = "22"
        draft.username = "voicemux"
        draft.privateKeyPEM = generatedKey.privateKeyPEM
        harness.model.updateDraft { setupDraft in
            setupDraft = draft
        }
        let cancelledSetupSessionID = harness.model.setupSessionID
        try harness.model.trustSetupHostKey(
            makeHostKeyChallenge(
                serverID: draft.serverID,
                host: draft.host
            ),
            setupSessionID: cancelledSetupSessionID
        )

        harness.model.cancelSetup()
        harness.model.beginNewServer()

        do {
            _ = try await harness.model.preflightPublicKeyInstallation(
                draft,
                setupSessionID: cancelledSetupSessionID
            )
            XCTFail("expected stale setup to reject install preflight")
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
        do {
            try harness.model.trustSetupHostKey(
                makeHostKeyChallenge(
                    serverID: draft.serverID,
                    host: "stale.example.test"
                ),
                setupSessionID: cancelledSetupSessionID
            )
            XCTFail("expected stale setup to reject host trust")
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }

        let recordedTargets = await recorder.recordedTargets()
        XCTAssertEqual(recordedTargets, [])
        XCTAssertEqual(try loadTrustedHostIdentities(root: harness.trustedHostRoot), [])
    }

    func testCancelEditServerRestoresExactPriorTrustIdentity() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()
        let updatedChallenge = makeChangedHostKeyChallenge(
            serverID: pair.server.id,
            host: "replacement.example.test",
            trustedIdentity: originalIdentity,
            receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
        )

        await harness.model.beginEditServer(serverID: pair.server.id)
        let setupSessionID = harness.model.setupSessionID
        try harness.model.trustSetupHostKey(
            updatedChallenge,
            setupSessionID: setupSessionID
        )
        await harness.model.showLibrary()

        XCTAssertEqual(harness.model.setupSessionID, setupSessionID)
        XCTAssertNotNil(harness.model.connectionSetup)

        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot),
            [originalIdentity]
        )
    }

    func testCancelEditServerRestoresOriginalTrustAbsence() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        await harness.model.load()

        await harness.model.beginEditServer(serverID: pair.server.id)
        try harness.model.trustSetupHostKey(
            makeHostKeyChallenge(
                serverID: pair.server.id,
                host: "replacement.example.test"
            ),
            setupSessionID: harness.model.setupSessionID
        )
        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(try loadTrustedHostIdentities(root: harness.trustedHostRoot), [])
    }

    func testCancelEditServerRejectsStaleInstallAndTrustCallbacks() async throws {
        let pair = makePasswordBackedServer()
        let recorder = RootModelPublicKeyInstallerRecorder(
            results: [.success(VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(), stderr: Data()))]
        )
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            publicKeyInstaller: makePublicKeyInstaller(recorder: recorder)
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()
        await harness.model.beginEditServer(serverID: pair.server.id)
        let generatedKey = SSHPrivateKeyInspector.generateEd25519()
        harness.model.updateDraft { draft in
            draft.authenticationKind = .privateKey
            draft.privateKeyPEM = generatedKey.privateKeyPEM
        }
        let draft = try setupDraft(from: harness.model)
        let setupSessionID = harness.model.setupSessionID
        try harness.model.trustSetupHostKey(
            makeChangedHostKeyChallenge(
                serverID: pair.server.id,
                host: "replacement.example.test",
                trustedIdentity: originalIdentity,
                receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
            ),
            setupSessionID: setupSessionID
        )
        harness.model.cancelSetup()

        do {
            _ = try await harness.model.preflightPublicKeyInstallation(
                draft,
                setupSessionID: setupSessionID
            )
            XCTFail("expected cancellation to reject install preflight")
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
        do {
            try harness.model.trustSetupHostKey(
                makeChangedHostKeyChallenge(
                    serverID: pair.server.id,
                    host: "stale.example.test",
                    trustedIdentity: originalIdentity,
                    receivedOpenSSHPublicKey: "ssh-ed25519 c3RhbGUtaG9zdC1rZXk="
                ),
                setupSessionID: setupSessionID
            )
            XCTFail("expected cancellation to reject stale host trust")
        } catch is CancellationError {
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }

        let recordedTargets = await recorder.recordedTargets()
        XCTAssertEqual(recordedTargets, [])
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot),
            [originalIdentity]
        )
        XCTAssertNil(harness.model.connectionSetup)
        XCTAssertEqual(harness.model.state, .library)
    }

    func testEditServerSaveFailureRestoresExactPriorTrustAndPreservesUnrelatedTrust() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        let unrelatedIdentity = TrustedHostIdentity(
            serverID: UUID(),
            host: "unrelated.example.test",
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 unrelated-host-key",
            trustedAt: Date(timeIntervalSince1970: 456)
        )
        try saveTrustedHostIdentities(
            [originalIdentity, unrelatedIdentity],
            root: harness.trustedHostRoot
        )
        await harness.model.load()

        await harness.model.beginEditServer(serverID: pair.server.id)
        try harness.model.trustSetupHostKey(
            makeChangedHostKeyChallenge(
                serverID: pair.server.id,
                host: "replacement.example.test",
                trustedIdentity: originalIdentity,
                receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
            ),
            setupSessionID: harness.model.setupSessionID
        )
        await harness.profileRepository.failNextSaveServer(
            with: ConnectionProfileRepositoryError.missingServer(pair.server.id)
        )

        await harness.model.saveAndConnect()

        guard case .failed = harness.model.state else {
            return XCTFail("expected terminal save failure")
        }
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot),
            [originalIdentity, unrelatedIdentity]
        )
    }

    func testEditServerSaveFailureRestoresTrustAbsenceAndPreservesUnrelatedTrust() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let unrelatedIdentity = TrustedHostIdentity(
            serverID: UUID(),
            host: "unrelated.example.test",
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 unrelated-host-key",
            trustedAt: Date(timeIntervalSince1970: 456)
        )
        try saveTrustedHostIdentities([unrelatedIdentity], root: harness.trustedHostRoot)
        await harness.model.load()

        await harness.model.beginEditServer(serverID: pair.server.id)
        try harness.model.trustSetupHostKey(
            makeHostKeyChallenge(
                serverID: pair.server.id,
                host: "replacement.example.test"
            ),
            setupSessionID: harness.model.setupSessionID
        )
        await harness.profileRepository.failNextSaveServer(
            with: ConnectionProfileRepositoryError.missingServer(pair.server.id)
        )

        await harness.model.saveAndConnect()

        guard case .failed = harness.model.state else {
            return XCTFail("expected terminal save failure")
        }
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot),
            [unrelatedIdentity]
        )
    }

    func testEditServerTrustRollbackFailurePreservesPrimarySaveError() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()

        await harness.model.beginEditServer(serverID: pair.server.id)
        try harness.model.trustSetupHostKey(
            makeChangedHostKeyChallenge(
                serverID: pair.server.id,
                host: "replacement.example.test",
                trustedIdentity: originalIdentity,
                receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
            ),
            setupSessionID: harness.model.setupSessionID
        )
        let trustedHostsFile = harness.trustedHostRoot
            .appendingPathComponent("trusted-hosts.json")
        try FileManager.default.removeItem(at: trustedHostsFile)
        try FileManager.default.createDirectory(
            at: trustedHostsFile,
            withIntermediateDirectories: false
        )
        let saveError = ConnectionProfileRepositoryError.missingServer(pair.server.id)
        await harness.profileRepository.failNextSaveServer(with: saveError)

        await harness.model.saveAndConnect()

        XCTAssertEqual(
            harness.model.state,
            .failed(String(describing: saveError))
        )
    }

    func testBeginEditServerSnapshotsTrustAfterCredentialLoad() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()
        // Launch discovery also reads this server's credential. Let it finish so
        // the load suspended below is the edit's.
        let launchDiscoveryFinished = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .loaded
        }
        XCTAssertTrue(launchDiscoveryFinished)
        await harness.credentialStore.suspendNextLoad()

        let beginEditTask = Task {
            await harness.model.beginEditServer(serverID: pair.server.id)
        }
        await harness.credentialStore.waitForSuspendedLoad()
        let replacementIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: "replacement.example.test",
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 replacement-host-key",
            trustedAt: Date(timeIntervalSince1970: 456)
        )
        try saveTrustedHostIdentity(replacementIdentity, root: harness.trustedHostRoot)
        await harness.credentialStore.resumeSuspendedLoad()
        await beginEditTask.value

        harness.model.cancelSetup()

        let retainedIdentity = try XCTUnwrap(
            loadTrustedHostIdentities(root: harness.trustedHostRoot).first
        )
        XCTAssertEqual(retainedIdentity, replacementIdentity)
    }

    func testSuccessfulEditServerRetainsAcceptedUpdatedTrust() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()
        let updatedChallenge = makeChangedHostKeyChallenge(
            serverID: pair.server.id,
            host: "replacement.example.test",
            trustedIdentity: originalIdentity,
            receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
        )

        await harness.model.beginEditServer(serverID: pair.server.id)
        try harness.model.trustSetupHostKey(
            updatedChallenge,
            setupSessionID: harness.model.setupSessionID
        )
        await harness.model.saveAndConnect()

        XCTAssertEqual(harness.model.state, .library)
        let retainedIdentity = try XCTUnwrap(
            loadTrustedHostIdentities(root: harness.trustedHostRoot).first
        )
        XCTAssertEqual(retainedIdentity.serverID, pair.server.id)
        XCTAssertEqual(retainedIdentity.host, updatedChallenge.host)
        XCTAssertEqual(
            retainedIdentity.openSSHPublicKey,
            updatedChallenge.receivedOpenSSHPublicKey
        )
    }

    func testEditServerSaveSerializesConcurrentCancellation() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()
        await harness.model.beginEditServer(serverID: pair.server.id)
        let replacementChallenge = makeChangedHostKeyChallenge(
            serverID: pair.server.id,
            host: "replacement.example.test",
            trustedIdentity: originalIdentity,
            receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
        )
        try harness.model.trustSetupHostKey(
            replacementChallenge,
            setupSessionID: harness.model.setupSessionID
        )
        harness.model.updateDraft { draft in
            draft.host = replacementChallenge.host
        }
        await harness.credentialStore.suspendNextLoad()

        let saveTask = Task {
            await harness.model.saveAndConnect()
        }
        await harness.credentialStore.waitForSuspendedLoad()
        XCTAssertTrue(harness.model.isSetupActionInProgress)

        harness.model.cancelSetup()

        guard harness.model.connectionSetup != nil else {
            await harness.credentialStore.resumeSuspendedLoad()
            _ = await saveTask.value
            return XCTFail("expected save to retain ownership of setup")
        }
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot)
                .map(\.openSSHPublicKey),
            [replacementChallenge.receivedOpenSSHPublicKey]
        )

        await harness.credentialStore.resumeSuspendedLoad()
        _ = await saveTask.value

        XCTAssertFalse(harness.model.isSetupActionInProgress)
        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.server(id: pair.server.id)?.host, replacementChallenge.host)
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot)
                .map(\.openSSHPublicKey),
            [replacementChallenge.receivedOpenSSHPublicKey]
        )
    }

    func testPostCommitEditServerFailureCannotResumeAcrossConcurrentCancellation() async throws {
        let pair = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()
        await harness.model.beginEditServer(serverID: pair.server.id)
        let replacementChallenge = makeChangedHostKeyChallenge(
            serverID: pair.server.id,
            host: "replacement.example.test",
            trustedIdentity: originalIdentity,
            receivedOpenSSHPublicKey: "ssh-ed25519 cmVwbGFjZW1lbnQtaG9zdC1rZXk="
        )
        try harness.model.trustSetupHostKey(
            replacementChallenge,
            setupSessionID: harness.model.setupSessionID
        )
        harness.model.updateDraft { draft in
            draft.host = replacementChallenge.host
        }
        await harness.profileRepository.suspendNextLoad(
            thenThrow: ConnectionProfileRepositoryError.missingServer(pair.server.id)
        )

        let saveTask = Task {
            await harness.model.saveAndConnect()
        }
        await harness.profileRepository.waitForSuspendedLoad()
        XCTAssertTrue(harness.model.isSetupActionInProgress)

        harness.model.cancelSetup()
        guard harness.model.connectionSetup != nil else {
            await harness.profileRepository.resumeSuspendedLoad()
            _ = await saveTask.value
            return XCTFail("expected save to retain ownership of setup")
        }

        await harness.profileRepository.resumeSuspendedLoad()
        _ = await saveTask.value

        XCTAssertFalse(harness.model.isSetupActionInProgress)
        guard case .failed = harness.model.state else {
            return XCTFail("expected the post-commit refresh failure")
        }
        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.server(id: pair.server.id)?.host, replacementChallenge.host)
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot)
                .map(\.openSSHPublicKey),
            [replacementChallenge.receivedOpenSSHPublicKey],
            "an older save failure must not consume a newer same-server trust snapshot"
        )
    }

    func testWorkspaceSetupCancellationPreservesAcceptedTrust() async throws {
        let pair = makePasswordBackedServer()
        let workspace = SavedWorkspace(serverID: pair.server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [workspace],
            identities: [pair.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("normal connection password"),
            identityID: pair.identity.id
        )
        let originalIdentity = TrustedHostIdentity(
            serverID: pair.server.id,
            host: pair.server.host,
            keyType: "ssh-ed25519",
            openSSHPublicKey: "ssh-ed25519 original-host-key",
            trustedAt: Date(timeIntervalSince1970: 123)
        )
        try saveTrustedHostIdentity(originalIdentity, root: harness.trustedHostRoot)
        await harness.model.load()

        harness.model.beginNewWorkspace(for: pair.server.id)
        let newWorkspaceChallenge = makeChangedHostKeyChallenge(
            serverID: pair.server.id,
            host: "new-workspace.example.test",
            trustedIdentity: originalIdentity,
            receivedOpenSSHPublicKey: "ssh-ed25519 bmV3LXdvcmtzcGFjZS1ob3N0LWtleQ=="
        )
        try harness.model.trustSetupHostKey(
            newWorkspaceChallenge,
            setupSessionID: harness.model.setupSessionID
        )
        harness.model.cancelSetup()

        let newWorkspaceIdentity = try XCTUnwrap(
            loadTrustedHostIdentities(root: harness.trustedHostRoot).first
        )
        await harness.model.beginEditWorkspace(
            serverID: pair.server.id,
            workspaceID: workspace.id
        )
        let editWorkspaceChallenge = makeChangedHostKeyChallenge(
            serverID: pair.server.id,
            host: "edit-workspace.example.test",
            trustedIdentity: newWorkspaceIdentity,
            receivedOpenSSHPublicKey: "ssh-ed25519 ZWRpdC13b3Jrc3BhY2UtaG9zdC1rZXk="
        )
        try harness.model.trustSetupHostKey(
            editWorkspaceChallenge,
            setupSessionID: harness.model.setupSessionID
        )
        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .library)
        let identities = try loadTrustedHostIdentities(root: harness.trustedHostRoot)
        XCTAssertEqual(identities.map(\.serverID), [pair.server.id])
        XCTAssertEqual(
            identities.map(\.openSSHPublicKey),
            [editWorkspaceChallenge.receivedOpenSSHPublicKey]
        )
    }

    func testSaveNewServerPersistsNoWorkspaceAndReturnsToLibrary() async throws {
        let verifier = RecordingSSHAccessVerifier(results: [.success(())])
        let discoverer = RecordingTmuxSessionDiscoverer(results: [.success(["base", "ops"])])
        let harness = makeRootModelHarness(
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            },
            sshAccessVerifier: { target, _, _ in
                try await verifier.verify(target)
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        harness.model.updateDraft { draft in
            draft.displayName = "Example Server"
            draft.host = "server.example.com"
            draft.port = "22"
            draft.username = "demo"
            draft.password = "demo-password"
        }

        let savedServerID = await harness.model.saveAndConnect()
        let serverID = try XCTUnwrap(savedServerID)

        let snapshot = try await harness.profileRepository.loadSnapshot()
        let server = try XCTUnwrap(snapshot.server(id: serverID))
        let identity = try XCTUnwrap(snapshot.identities.first)
        let savedCredential = try await harness.credentialStore.loadCredential(identityID: identity.id)
        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)
        XCTAssertEqual(server.displayName, "Example Server")
        XCTAssertEqual(snapshot.servers, [server])
        XCTAssertTrue(snapshot.workspaces.isEmpty)
        XCTAssertEqual(snapshot.identities, [identity])
        XCTAssertEqual(server.identityID, identity.id)
        XCTAssertEqual(identity.name, "Example Server")
        XCTAssertEqual(identity.authenticationKind, .password)
        XCTAssertEqual(savedCredential, .password("demo-password"))
        // Discovery runs after the server is saved, not as its verification. Waited for as it is published, not
        // polled against a clock a busy runner outran.
        let didDiscover = await firstObserved({ harness.model.sessionDiscoveries }) {
            ($0[serverID] ?? .idle).tmux.sessionNames == ["base", "ops"]
        }
        XCTAssertTrue(didDiscover, "\(harness.model.sessionDiscovery(for: serverID))")
        let verifiedTargets = await verifier.targets()
        let verifiedTarget = try XCTUnwrap(verifiedTargets.first)
        XCTAssertEqual(verifiedTarget.server, server)
        XCTAssertEqual(verifiedTarget.sshAuth.username, "demo")
        XCTAssertEqual(verifiedTarget.sshAuth.credential, .password("demo-password"))
    }

    func testDiscoveryFailureOtherThanTmuxStaysGeneric() async throws {
        let pair = makePasswordBackedServer()
        let discoverer = RecordingTmuxSessionDiscoverer(
            results: [.failure(SSHAccessVerificationError.commandFailed(status: 1))]
        )
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        let discoveryFailed = await waitUntil {
            harness.model.sessionDiscovery(for: pair.server.id).tmux.phase == .failed
        }
        XCTAssertTrue(discoveryFailed)
        XCTAssertNil(harness.model.sessionDiscovery(for: pair.server.id).tmux.problem)
    }

    func testNewServerVerificationFailureKeepsDraftWithoutPersistingProfile() async throws {
        let harness = makeRootModelHarness(
            sshAccessVerifier: { _, _, _ in
                throw SSHAccessVerificationError.commandFailed(status: 1)
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        harness.model.updateDraft { draft in
            draft.displayName = "Example Server"
            draft.host = "server.example.com"
            draft.port = "22"
            draft.username = "demo"
            draft.password = "demo-password"
        }

        let savedServerID = await harness.model.saveAndConnect()
        XCTAssertNil(savedServerID)

        let setup = try XCTUnwrap(harness.model.connectionSetup)
        XCTAssertEqual(setup.draft.displayName, "Example Server")
        XCTAssertEqual(
            setup.submissionIssue,
            .verificationFailed(
                "The server accepted the login but couldn't run a command (exit status 1)."
            )
        )
        let snapshot = try await harness.profileRepository.loadSnapshot()
        let credentials = await harness.credentialStore.credentialsSnapshot()
        XCTAssertEqual(snapshot, .empty)
        XCTAssertEqual(credentials, [:])
    }

    /// A key made on this device that can't sign fails before the server sees it, so Add Server says what's wrong
    /// with the key, not that the server rejected it.
    func testNewServerWithADeviceKeyThatCantSignSaysWhyNotThatTheServerRejectedIt() async throws {
        let key = SecureEnclaveSSHKey(representation: Data([1]), publicKey: P256.Signing.PrivateKey().publicKey.x963Representation)
        let harness = makeRootModelHarness(
            sshAccessVerifier: { _, _, _ in
                throw SecureEnclaveSSHError.keyUnusable
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        harness.model.updateDraft { draft in
            draft.displayName = "Example Server"
            draft.host = "server.example.com"
            draft.port = "22"
            draft.username = "demo"
            draft.authenticationKind = .privateKey
            draft.secureEnclaveKey = key
        }

        let savedServerID = await harness.model.saveAndConnect()

        XCTAssertNil(savedServerID)
        XCTAssertEqual(
            harness.model.connectionSetup?.submissionIssue,
            .verificationFailed(SecureEnclaveSSHError.keyUnusable.localizedDescription)
        )
    }

    func testNewServerHostKeyTrustRetriesVerificationBeforePersistence() async throws {
        let verifier = RecordingSSHAccessVerifier(results: [])
        let discoverer = RecordingTmuxSessionDiscoverer(results: [.success(["base"])])
        let harness = makeRootModelHarness(
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            },
            sshAccessVerifier: { target, _, _ in
                try await verifier.verify(target)
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        let serverID = try setupDraft(from: harness.model).serverID
        let challenge = makeHostKeyChallenge(
            serverID: serverID,
            host: "server.example.com"
        )
        await verifier.appendResults([
            .failure(TrustedHostStoreError.hostKeyTrustRequired(challenge)),
            .success(()),
        ])
        harness.model.updateDraft { draft in
            draft.displayName = "Example Server"
            draft.host = challenge.host
            draft.port = "22"
            draft.username = "demo"
            draft.password = "demo-password"
        }

        let firstSaveResult = await harness.model.saveAndConnect()
        XCTAssertNil(firstSaveResult)
        XCTAssertEqual(
            harness.model.connectionSetup?.submissionIssue,
            .hostKeyTrustRequired(challenge)
        )
        let snapshotBeforeTrust = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshotBeforeTrust, .empty)

        XCTAssertTrue(
            harness.model.trustNewServerHostKey(
                challenge,
                setupSessionID: harness.model.setupSessionID
            )
        )
        let savedServerID = await harness.model.saveAndConnect()

        XCTAssertEqual(savedServerID, serverID)
        let verifiedTargets = await verifier.targets()
        XCTAssertEqual(verifiedTargets.count, 2)
        let didDiscover = await waitUntil {
            harness.model.sessionDiscovery(for: serverID).tmux.sessionNames == ["base"]
        }
        XCTAssertTrue(didDiscover)
    }

    func testNewServerPersistenceFailureKeepsDraftAndTrustUntilCancel() async throws {
        let verifier = RecordingSSHAccessVerifier(results: [])
        let harness = makeRootModelHarness(
            sshAccessVerifier: { target, _, _ in
                try await verifier.verify(target)
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        let serverID = try setupDraft(from: harness.model).serverID
        let challenge = makeHostKeyChallenge(
            serverID: serverID,
            host: "server.example.com"
        )
        await verifier.appendResults([
            .failure(TrustedHostStoreError.hostKeyTrustRequired(challenge)),
            .success(()),
        ])
        harness.model.updateDraft { draft in
            draft.displayName = "Example Server"
            draft.host = challenge.host
            draft.port = "22"
            draft.username = "demo"
            draft.password = "demo-password"
        }
        let submittedDraft = try setupDraft(from: harness.model)

        _ = await harness.model.saveAndConnect()
        XCTAssertTrue(
            harness.model.trustNewServerHostKey(
                challenge,
                setupSessionID: harness.model.setupSessionID
            )
        )
        await harness.profileRepository.failNextSaveServer(
            with: ConnectionProfileRepositoryError.missingServer(serverID)
        )

        let saveResult = await harness.model.saveAndConnect()

        XCTAssertNil(saveResult)
        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(harness.model.connectionSetup?.draft, submittedDraft)
        XCTAssertEqual(harness.model.connectionSetup?.submissionIssue, .saveFailed)
        let snapshot = try await harness.profileRepository.loadSnapshot()
        let credentials = await harness.credentialStore.credentialsSnapshot()
        XCTAssertEqual(snapshot, .empty)
        XCTAssertEqual(credentials, [:])
        XCTAssertEqual(
            try loadTrustedHostIdentities(root: harness.trustedHostRoot).map(\.serverID),
            [serverID]
        )

        harness.model.cancelSetup()

        XCTAssertNil(harness.model.connectionSetup)
        XCTAssertEqual(try loadTrustedHostIdentities(root: harness.trustedHostRoot), [])
    }

    func testSaveNewServerPersistsNoneAuthenticationWithoutCredential() async throws {
        let verifier = RecordingSSHAccessVerifier(results: [.success(())])
        let harness = makeRootModelHarness(
            sshAccessVerifier: { target, _, _ in
                try await verifier.verify(target)
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        harness.model.updateDraft { draft in
            draft.displayName = "Tailscale Server"
            draft.host = "100.64.0.1"
            draft.port = "22"
            draft.username = "demo"
            draft.authenticationKind = .none
            draft.password = ""
            draft.sessionName = "base"
        }

        let savedServerID = await harness.model.saveAndConnect()
        let serverID = try XCTUnwrap(savedServerID)

        let snapshot = try await harness.profileRepository.loadSnapshot()
        let identity = try XCTUnwrap(snapshot.identities.first)
        let savedCredential = try await harness.credentialStore.loadCredential(identityID: identity.id)
        let verifiedTargets = await verifier.targets()
        let verifiedTarget = try XCTUnwrap(verifiedTargets.first)
        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)
        XCTAssertEqual(snapshot.server(id: serverID)?.identityID, identity.id)
        XCTAssertTrue(snapshot.workspaces.isEmpty)
        XCTAssertEqual(identity.authenticationKind, .none)
        XCTAssertNil(savedCredential)
        XCTAssertEqual(verifiedTarget.sshAuth.credential, .none)
    }

    func testSaveNewServerPersistsEnclaveReferenceAndPublicKeyMetadata() async throws {
        let key = SecureEnclaveSSHKey(representation: Data([1]), publicKey: P256.Signing.PrivateKey().publicKey.x963Representation)
        let credential = SSHPrivateKeyCredential(privateKeyPEM: "", secureEnclaveKey: key)
        let verifier = RecordingSSHAccessVerifier(results: [.success(())])
        let harness = makeRootModelHarness(
            sshAccessVerifier: { target, _, _ in
                try await verifier.verify(target)
            }
        )
        await harness.model.load()
        harness.model.beginNewServer()
        harness.model.updateDraft { draft in
            draft.displayName = "Tailscale Server"
            draft.host = "100.64.0.1"
            draft.port = "22"
            draft.username = "demo"
            draft.authenticationKind = .privateKey
            draft.secureEnclaveKey = key
            draft.password = ""
            draft.sessionName = "base"
        }

        let savedServerID = await harness.model.saveAndConnect()
        let serverID = try XCTUnwrap(savedServerID)

        let snapshot = try await harness.profileRepository.loadSnapshot()
        let identity = try XCTUnwrap(snapshot.identities.first)
        let savedCredential = try await harness.credentialStore.loadCredential(identityID: identity.id)
        let verifiedTargets = await verifier.targets()
        let verifiedTarget = try XCTUnwrap(verifiedTargets.first)
        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)
        XCTAssertEqual(snapshot.server(id: serverID)?.identityID, identity.id)
        XCTAssertTrue(snapshot.workspaces.isEmpty)
        XCTAssertEqual(identity.authenticationKind, .privateKey)
        XCTAssertEqual(identity.publicFingerprint, try key.inspect().publicFingerprint)
        XCTAssertEqual(savedCredential, .privateKey(credential))
        XCTAssertEqual(verifiedTarget.sshAuth.credential, .privateKey(credential))
        let draft = TmuxConnectionDraft(server: verifiedTarget.server, workspace: verifiedTarget.workspace, identity: identity, credential: savedCredential)
        let installTarget = try harness.model.publicKeyInstallTarget(for: draft)
        XCTAssertEqual(installTarget.privateKey, credential)
        XCTAssertEqual(installTarget.publicKeyLine, try key.inspect().publicKeyLine)
    }

    /// A session whose saved key isn't on this device, as after moving to a new one, opens Edit Server to add a
    /// key instead of failing the app.
    func testOpeningASessionWhoseKeyIsMissingOpensEditServer() async throws {
        let identity = SSHIdentity(name: "Mac mini", authenticationKind: .privateKey)
        let server = SavedServer(displayName: "Mac mini", host: "mac-mini.local", username: "test", identityID: identity.id)
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], identities: [identity])

        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        XCTAssertEqual(harness.model.state, .library)
        guard case .editServer(let serverID, let reconnectWorkspaceID, _)? = harness.model.connectionSetup?.mode else {
            return XCTFail("expected Edit Server, got \(String(describing: harness.model.connectionSetup?.mode))")
        }
        XCTAssertEqual(serverID, server.id)
        XCTAssertEqual(reconnectWorkspaceID, workspace.id)
        XCTAssertEqual(harness.model.connectionSetup?.draft.authenticationKind, .privateKey)
        XCTAssertNil(harness.model.connectionSetup?.draft.secureEnclaveKey)
        XCTAssertEqual(harness.model.connectionSetup?.draft.privateKeyPEM, "")
    }

    /// A session discovery found but that isn't saved, whose server's password went missing: Edit Server takes
    /// the password, then connects to that session and saves it, as any other discovered open does.
    func testADiscoveredSessionNeedingThePasswordConnectsOnceTheSetupIsSaved() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let fixture = makeRootModelFixture(
            servers: [server],
            tmuxTransport: { _ in DeterministicTmuxControlTransport(chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()]) },
            tmuxSessions: ["main"]
        )
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        await fixture.model.refreshSessionsAndWait(for: server.id)
        try await fixture.deletePassword(server.id)
        let locator = SessionLocator(backend: .tmux, name: "main")

        await fixture.model.connectToDiscoveredSession(locator, on: server.id)

        guard case .editServer(server.id, nil, let unsaved?)? = fixture.model.connectionSetup?.mode else {
            return XCTFail("expected Edit Server for the unsaved session, got \(String(describing: fixture.model.connectionSetup?.mode))")
        }
        XCTAssertEqual(unsaved.locator, locator)
        XCTAssertTrue(fixture.model.activeSessions.isEmpty)

        fixture.model.updateDraft { $0.password = "new-password" }
        await fixture.model.saveAndConnect()

        XCTAssertNil(fixture.model.connectionSetup)
        XCTAssertEqual(
            fixture.model.activeSessions.map { [$0.target.server.id.uuidString, $0.target.locator.name] },
            [[server.id.uuidString, "main"]]
        )
        XCTAssertEqual(fixture.model.state, .terminal(unsaved.id))
        // The library is reloaded from the profile store, so finding it there means it was saved.
        let saved = try XCTUnwrap(fixture.model.library.workspace(id: unsaved.id), "the discovered session was not saved")
        XCTAssertEqual(saved.serverID, server.id)
        XCTAssertEqual(saved.locator, locator)

        // The terminal's repair buttons work on it, since it is now in the library.
        await fixture.model.beginCredentialRepair(for: unsaved.id)
        guard case .editServer(server.id, unsaved.id?, nil)? = fixture.model.connectionSetup?.mode else {
            return XCTFail("expected credential repair for the saved session, got \(String(describing: fixture.model.connectionSetup?.mode))")
        }
        fixture.model.cancelSetup()
        await fixture.model.beginServerRepair(for: unsaved.id)
        guard case .editServer(server.id, unsaved.id?, nil)? = fixture.model.connectionSetup?.mode else {
            return XCTFail("expected server repair for the saved session, got \(String(describing: fixture.model.connectionSetup?.mode))")
        }
    }

    /// Closing that setup connects nothing.
    func testADiscoveredSessionNeedingThePasswordStaysClosedWhenTheSetupIsCancelled() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let fixture = makeRootModelFixture(servers: [server], tmuxSessions: ["main"])
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        await fixture.model.refreshSessionsAndWait(for: server.id)
        try await fixture.deletePassword(server.id)

        await fixture.model.connectToDiscoveredSession(SessionLocator(backend: .tmux, name: "main"), on: server.id)
        XCTAssertNotNil(fixture.model.connectionSetup)
        fixture.model.cancelSetup()

        XCTAssertNil(fixture.model.connectionSetup)
        XCTAssertTrue(fixture.model.activeSessions.isEmpty)
        XCTAssertEqual(fixture.model.state, .library)
    }

    func testLoadWithSavedProfileShowsLibraryInsteadOfAutoOpeningTerminal() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)

        await harness.model.load()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(harness.model.activeSessions, [])
        XCTAssertEqual(harness.model.library.workspaces, [workspace])
    }

    func testLoadPrewarmsLatestSSHWorkspacePerRecentServer() async throws {
        let now = Date()
        let firstServer = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let secondServer = SavedServer(
            displayName: "Logs Host",
            host: "logs.example.test",
            username: "logger"
        )
        let olderFirstWorkspace = SavedWorkspace(
            serverID: firstServer.id,
            sessionName: "older",
            lastOpenedAt: now.addingTimeInterval(-120)
        )
        let newestFirstWorkspace = SavedWorkspace(
            serverID: firstServer.id,
            sessionName: "newest",
            lastOpenedAt: now
        )
        let secondWorkspace = SavedWorkspace(
            serverID: secondServer.id,
            sessionName: "logs",
            lastOpenedAt: now.addingTimeInterval(-30)
        )
        let prewarmer = RecordingSSHConnectionPrewarmer()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [firstServer, secondServer],
            workspaces: [
                olderFirstWorkspace,
                newestFirstWorkspace,
                secondWorkspace,
            ],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            sshConnectionPrewarmer: { target, _, _ in
                prewarmer.record(target)
            }
        )
        try await harness.credentialHelper.savePassword("first-secret", for: firstServer.id)
        try await harness.credentialHelper.savePassword("second-secret", for: secondServer.id)

        await harness.model.load()

        let didPrewarm = await waitUntil {
            prewarmer.targets.count == 2
        }
        XCTAssertTrue(didPrewarm)

        let targets = prewarmer.targets
        XCTAssertEqual(Set(targets.map(\.server.id)), Set([firstServer.id, secondServer.id]))
        XCTAssertTrue(targets.contains { $0.workspace.id == newestFirstWorkspace.id })
        XCTAssertFalse(targets.contains { $0.workspace.id == olderFirstWorkspace.id })

        let didPrepareTransports = await waitUntil {
            transportFactory.events.filter { event in
                if case .prepared = event { return true }
                return false
            }.count == 2
        }
        XCTAssertTrue(didPrepareTransports)
        XCTAssertEqual(
            Set(transportFactory.targets.map(\.workspace.id)),
            Set([newestFirstWorkspace.id, secondWorkspace.id])
        )
    }

    func testLibraryPrewarmSkipsServersWithActiveSessions() async throws {
        let now = Date()
        let activePasswordBackedServer = makePasswordBackedServer(
            displayName: "Active Host",
            host: "active.example.test",
            username: "active"
        )
        let secondPasswordBackedServer = makePasswordBackedServer(
            displayName: "Second Host",
            host: "second.example.test",
            username: "second"
        )
        let activeServer = activePasswordBackedServer.server
        let secondServer = secondPasswordBackedServer.server
        let activeWorkspace = SavedWorkspace(
            serverID: activeServer.id,
            sessionName: "active",
            lastOpenedAt: now
        )
        let secondWorkspace = SavedWorkspace(
            serverID: secondServer.id,
            sessionName: "second",
            lastOpenedAt: now.addingTimeInterval(-10)
        )
        let prewarmer = RecordingSSHConnectionPrewarmer()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [activeServer],
            workspaces: [activeWorkspace],
            identities: [activePasswordBackedServer.identity],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            sshConnectionPrewarmer: { target, _, _ in
                prewarmer.record(target)
            }
        )
        try await harness.credentialStore.saveCredential(
            .password("active-secret"),
            identityID: activePasswordBackedServer.identity.id
        )

        await harness.model.load()
        // The prewarms run on their own tasks: a full suite on a loaded Mac took over the default second to reach
        // them, so these waits allow ten (they end as soon as the prewarm is seen).
        let didInitialPrewarm = await waitUntil(timeout: 10) {
            prewarmer.targets.count == 1
                && transportFactory.events.filter { event in
                    if case .prepared = event { return true }
                    return false
                }.count == 1
        }
        XCTAssertTrue(didInitialPrewarm)

        await harness.model.connect(to: activeWorkspace.id)
        XCTAssertEqual(harness.model.activeSessions.first?.target.server.id, activeServer.id)
        prewarmer.reset()
        transportFactory.reset()
        try await harness.profileRepository.saveProfile(
            server: secondServer,
            workspace: secondWorkspace
        )
        try await harness.profileRepository.saveIdentity(secondPasswordBackedServer.identity)
        try await harness.credentialStore.saveCredential(
            .password("second-secret"),
            identityID: secondPasswordBackedServer.identity.id
        )

        await harness.model.showLibrary()

        let didPrewarmInactiveServers = await waitUntil(timeout: 10) {
            prewarmer.targets.count == 1
                && transportFactory.targets.map(\.server.id) == [secondServer.id]
        }
        XCTAssertTrue(didPrewarmInactiveServers)

        XCTAssertEqual(
            Set(prewarmer.targets.map(\.server.id)),
            Set([secondServer.id])
        )
        XCTAssertFalse(prewarmer.targets.contains { $0.server.id == activeServer.id })
        XCTAssertEqual(
            Set(transportFactory.targets.map(\.server.id)),
            Set([secondServer.id])
        )
        XCTAssertFalse(transportFactory.targets.contains { $0.server.id == activeServer.id })
    }

    func testInFlightLibraryPrewarmDoesNotPrepareAfterActivation() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let prewarmer = SuspendingSSHConnectionPrewarmer()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            sshConnectionPrewarmer: { target, _, _ in
                await prewarmer.recordAndSuspend(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        let didStartLibraryPrewarm = await waitUntil {
            prewarmer.targets.map(\.workspace.id) == [workspace.id]
        }
        XCTAssertTrue(didStartLibraryPrewarm)

        await harness.model.connect(to: workspace.id)
        let didPrepareActivation = await waitUntil {
            transportFactory.preparedIDs.count == 1
        }
        XCTAssertTrue(didPrepareActivation)

        prewarmer.resumeAll()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(transportFactory.targets.map(\.workspace.id), [workspace.id])
        XCTAssertEqual(transportFactory.preparedIDs.count, 1)
    }

    func testInFlightLibraryPrewarmDoesNotPrepareStaleTargetAfterServerEdit() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let prewarmer = SuspendingSSHConnectionPrewarmer()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            sshConnectionPrewarmer: { target, _, _ in
                await prewarmer.recordAndSuspend(target)
            }
        )
        try await harness.credentialStore.saveCredential(
            .password("secret"),
            identityID: passwordBackedServer.identity.id
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        let didStartLibraryPrewarm = await waitUntil {
            prewarmer.targets.map(\.workspace.id) == [workspace.id]
        }
        XCTAssertTrue(didStartLibraryPrewarm)

        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.host = "new-build.example.test"
            draft.password = "new-secret"
        }
        await harness.model.saveAndConnect()
        XCTAssertEqual(harness.model.state, .library)

        // Saving also starts a prewarm of the edited server, which may already be suspended; only the
        // one started before the edit is resumed here.
        prewarmer.resume { $0.server.host == server.host }
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(transportFactory.targets, [])

        let didStartEditedServerPrewarm = await waitUntil {
            prewarmer.targets.map(\.server.host) == [server.host, "new-build.example.test"]
        }
        XCTAssertTrue(didStartEditedServerPrewarm)
        prewarmer.resumeAll()
        let didPrepareEditedServer = await waitUntil { transportFactory.preparedIDs.count == 1 }
        XCTAssertTrue(didPrepareEditedServer)
        XCTAssertEqual(transportFactory.targets.map(\.server.host), ["new-build.example.test"])
    }

    func testInFlightLibraryPrewarmDoesNotPrepareAfterSettingsChange() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let prewarmer = SuspendingSSHConnectionPrewarmer()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            sshConnectionPrewarmer: { target, _, _ in
                await prewarmer.recordAndSuspend(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        let didStartLibraryPrewarm = await waitUntil {
            prewarmer.targets.map(\.workspace.id) == [workspace.id]
        }
        XCTAssertTrue(didStartLibraryPrewarm)

        await harness.model.updateTerminalSettings { settings in
            settings.fontSize = TerminalSettings.defaultExplicitFontSize
        }
        XCTAssertEqual(harness.model.state, .library)

        prewarmer.resumeAll()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(transportFactory.targets, [])
    }

    func testActivationClosesPassivePreparedTransportsForSameServer() async throws {
        let now = Date()
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let warmedWorkspace = SavedWorkspace(
            serverID: server.id,
            sessionName: "warmed",
            lastOpenedAt: now
        )
        let activatedWorkspace = SavedWorkspace(
            serverID: server.id,
            sessionName: "activated",
            lastOpenedAt: now.addingTimeInterval(-60)
        )
        let prewarmer = RecordingSSHConnectionPrewarmer()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [warmedWorkspace, activatedWorkspace],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            sshConnectionPrewarmer: { target, _, _ in
                prewarmer.record(target)
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        let didPrepareWarmedWorkspace = await waitUntil {
            prewarmer.targets.map(\.workspace.id) == [warmedWorkspace.id]
                && transportFactory.events.filter { event in
                    if case .prepared = event { return true }
                    return false
                }.count == 1
        }
        XCTAssertTrue(didPrepareWarmedWorkspace)
        let warmedTransportID = try XCTUnwrap(transportFactory.createdIDs.first)

        await harness.model.connect(to: activatedWorkspace.id)

        let didCloseWarmedAndPrepareActivated = await waitUntil {
            transportFactory.events.contains(.closed(warmedTransportID))
                && transportFactory.targets.map(\.workspace.id).contains(activatedWorkspace.id)
                && transportFactory.preparedIDs.count == 2
        }
        XCTAssertTrue(didCloseWarmedAndPrepareActivated)

        // The activated transport was claimed by the model itself; a
        // later request creates a fresh one.
        let activeTarget = try XCTUnwrap(harness.model.activeSessions.first?.target)
        XCTAssertEqual(activeTarget.workspace.id, activatedWorkspace.id)
        let activatedTransportID = try XCTUnwrap(transportFactory.createdIDs.last)
        let fresh = harness.model.makeTransport(for: activeTarget)
        let freshTransport = try XCTUnwrap(fresh as? RecordingRootTmuxControlTransport)
        XCTAssertNotEqual(freshTransport.id, activatedTransportID)
    }

    func testBeginNewWorkspaceUsesExistingServerAndLeavesSessionNameForUserInput() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.showLibrary()

        XCTAssertTrue(harness.model.beginNewWorkspace(for: server.id))

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(setup.draft.displayName, server.displayName)
        XCTAssertEqual(setup.draft.host, server.host)
        XCTAssertEqual(setup.draft.username, server.username)
        XCTAssertEqual(setup.draft.sessionName, "")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .newWorkspace(server.id))
    }

    func testBeginNewWorkspaceReportsFailureWhileAnotherSetupOwnsTheModel() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let harness = makeRootModelHarness(
            servers: [passwordBackedServer.server],
            identities: [passwordBackedServer.identity]
        )
        await harness.model.load()
        harness.model.beginNewServer()

        XCTAssertFalse(
            harness.model.beginNewWorkspace(for: passwordBackedServer.server.id)
        )
        XCTAssertEqual(harness.model.connectionSetup?.mode, .newServer)
    }

    func testBeginNewWorkspaceDoesNotGenerateSessionNameFromExistingWorkspaces() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let generated = SavedWorkspace(serverID: server.id, sessionName: "session-2")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [base, generated],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        harness.model.beginNewWorkspace(for: server.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(setup.draft.sessionName, "")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .newWorkspace(server.id))
    }

    func testCancelNewWorkspaceFromTerminalReturnsToOriginatingSession() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        harness.model.beginNewWorkspace(for: server.id)
        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
        XCTAssertNotNil(harness.model.connectionSetup)
        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
        XCTAssertNil(harness.model.connectionSetup)
        XCTAssertEqual(harness.model.activeSessions.map(\.id), [workspace.id])
    }

    func testCancelNewWorkspaceFallsBackToLibraryWhenOriginatingSessionIsGone() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        harness.model.beginNewWorkspace(for: server.id)
        harness.model.disconnectActiveSession(workspace.id)
        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)
    }

    func testCancelNewWorkspaceFromLibraryReturnsToLibrary() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        await harness.model.load()

        harness.model.beginNewWorkspace(for: server.id)
        XCTAssertEqual(harness.model.state, .library)
        XCTAssertNotNil(harness.model.connectionSetup)
        harness.model.cancelSetup()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertNil(harness.model.connectionSetup)
    }

    func testNewWorkspaceSavesTypedSessionNameAndConnectsExistingServer() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        harness.model.beginNewWorkspace(for: server.id)
        harness.model.updateDraft { draft in
            draft.sessionName = "claude"
        }

        await harness.model.saveAndConnect()

        guard
            case .terminal(let activeWorkspaceID) = harness.model.state,
            let activeSession = harness.model.activeSessions.first
        else {
            XCTFail("expected terminal state")
            return
        }

        XCTAssertEqual(activeWorkspaceID, activeSession.target.workspace.id)
        XCTAssertEqual(activeSession.target.server, server)
        XCTAssertEqual(activeSession.target.workspace.sessionName, "claude")
        XCTAssertEqual(activeSession.target.sshAuth.credential, .password("demo-password"))

        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.sessionName), ["claude"])
    }

    func testNewWorkspaceValidationDoesNotRequireHiddenServerFields() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        harness.model.beginNewWorkspace(for: server.id)
        harness.model.updateDraft { draft in
            draft.sessionName = "scratch"
            draft.password = ""
        }

        await harness.model.saveAndConnect()

        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.sessionName), ["scratch"])

        guard
            case .terminal(let activeWorkspaceID) = harness.model.state,
            let activeSession = harness.model.activeSessions.first
        else {
            XCTFail("expected terminal state")
            return
        }

        XCTAssertEqual(activeWorkspaceID, snapshot.workspaces.first?.id)
        XCTAssertEqual(activeSession.target.server, server)
        XCTAssertEqual(activeSession.target.workspace.sessionName, "scratch")
        XCTAssertEqual(activeSession.target.sshAuth.credential, .password("demo-password"))
    }

    func testBeginEditServerLoadsServerScopedDraftWithoutReconnectTarget() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let base = SavedWorkspace(
            serverID: server.id,
            sessionName: "base",
            lastOpenedAt: Date(timeIntervalSince1970: 100)
        )
        let logs = SavedWorkspace(
            serverID: server.id,
            sessionName: "logs",
            lastOpenedAt: Date(timeIntervalSince1970: 200)
        )
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [base, logs],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginEditServer(serverID: server.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(setup.draft.displayName, server.displayName)
        XCTAssertEqual(setup.draft.sessionName, "logs")
        XCTAssertEqual(setup.draft.password, "demo-password")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .editServer(server.id, reconnectWorkspaceID: nil))
    }

    func testBeginEditServerWorksWithoutExistingWorkspaces() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginEditServer(serverID: server.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(setup.draft.displayName, server.displayName)
        XCTAssertEqual(setup.draft.sessionName, "")
        XCTAssertEqual(setup.draft.password, "demo-password")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .editServer(server.id, reconnectWorkspaceID: nil))
    }

    func testBeginEditServerLoadsNoneIdentityWithoutCredential() async throws {
        let identity = SSHIdentity(
            name: "Tailscale Node",
            authenticationKind: .none
        )
        let server = SavedServer(
            displayName: "Tailscale Node",
            host: "100.64.0.1",
            username: "demo",
            identityID: identity.id
        )
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [identity]
        )
        await harness.model.load()

        await harness.model.beginEditServer(serverID: server.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }
        XCTAssertEqual(setup.draft.authenticationKind, .none)
        XCTAssertEqual(setup.draft.password, "")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .editServer(server.id, reconnectWorkspaceID: nil))
    }

    func testBeginCredentialRepairCapturesReconnectWorkspace() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginCredentialRepair(for: workspace.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(setup.draft.displayName, server.displayName)
        XCTAssertEqual(setup.draft.sessionName, workspace.sessionName)
        XCTAssertEqual(setup.draft.password, "demo-password")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .editServer(server.id, reconnectWorkspaceID: workspace.id))
    }

    func testCredentialRepairReconnectsOriginalWorkspaceWithoutDuplication() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("old-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginCredentialRepair(for: workspace.id)
        harness.model.updateDraft { draft in
            draft.password = "new-password"
        }

        await harness.model.saveAndConnect()

        guard
            case .terminal(let activeWorkspaceID) = harness.model.state,
            let activeSession = harness.model.activeSessions.first
        else {
            XCTFail("expected terminal state")
            return
        }

        XCTAssertEqual(activeWorkspaceID, workspace.id)
        XCTAssertEqual(activeSession.target.workspace.id, workspace.id)
        XCTAssertEqual(activeSession.target.workspace.sessionName, workspace.sessionName)
        XCTAssertEqual(activeSession.target.sshAuth.credential, .password("new-password"))

        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.id), [workspace.id])
        let savedCredential = try await harness.credentialStore.loadCredential(
            identityID: passwordBackedServer.identity.id
        )
        XCTAssertEqual(savedCredential, .password("new-password"))
    }

    func testBeginServerRepairCapturesReconnectWorkspace() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginServerRepair(for: workspace.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(setup.draft.displayName, server.displayName)
        XCTAssertEqual(setup.draft.sessionName, workspace.sessionName)
        XCTAssertEqual(setup.draft.password, "demo-password")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .editServer(server.id, reconnectWorkspaceID: workspace.id))
    }

    func testServerRepairReconnectsOriginalWorkspaceWithoutDuplication() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginServerRepair(for: workspace.id)
        harness.model.updateDraft { draft in
            draft.host = "reachable.example.test"
        }

        await harness.model.saveAndConnect()

        guard
            case .terminal(let activeWorkspaceID) = harness.model.state,
            let activeSession = harness.model.activeSessions.first
        else {
            XCTFail("expected terminal state")
            return
        }

        XCTAssertEqual(activeWorkspaceID, workspace.id)
        XCTAssertEqual(activeSession.target.workspace.id, workspace.id)
        XCTAssertEqual(activeSession.target.workspace.sessionName, workspace.sessionName)
        XCTAssertEqual(activeSession.target.server.host, "reachable.example.test")

        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.id), [workspace.id])
        XCTAssertEqual(snapshot.servers.map(\.host), ["reachable.example.test"])
    }

    func testBeginEditWorkspaceUsesSessionScopedEditing() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [base, logs],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.beginEditWorkspace(serverID: server.id, workspaceID: logs.id)

        guard let setup = harness.model.connectionSetup else {
            XCTFail("expected setup state")
            return
        }

        XCTAssertEqual(setup.draft.displayName, server.displayName)
        XCTAssertEqual(setup.draft.sessionName, "logs")
        XCTAssertEqual(setup.draft.password, "")
        XCTAssertEqual(setup.validation, .empty)
        XCTAssertEqual(setup.mode, .editWorkspace(server.id, logs.id))
    }

    func testEditServerSavesServerWithoutCreatingWorkspaceOrOpeningTerminal() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.displayName = "Build Host Updated"
            draft.host = "updated.example.com"
            draft.password = "updated-demo-password"
        }

        await harness.model.saveAndConnect()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(harness.model.activeSessions, [])
        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.servers.map(\.displayName), ["Build Host Updated"])
        XCTAssertEqual(snapshot.servers.map(\.host), ["updated.example.com"])
        XCTAssertEqual(snapshot.servers.first?.identityID, passwordBackedServer.identity.id)
        XCTAssertEqual(snapshot.workspaces, [])
        let savedCredential = try await harness.credentialStore.loadCredential(
            identityID: passwordBackedServer.identity.id
        )
        XCTAssertEqual(savedCredential, .password("updated-demo-password"))
    }

    func testEditServerChecksSessionsAgainWithTheSavedProfile() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let discoverer = RecordingTmuxSessionDiscoverer(results: [
            .failure(
                RemoteProgramFailure.notFound
            ),
            .success(["base"]),
        ])
        let harness = makeRootModelHarness(
            servers: [server],
            identities: [passwordBackedServer.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        let sawMissingTmux = await waitUntil {
            harness.model.sessionDiscovery(for: server.id).tmux.problem == .notFound
        }
        XCTAssertTrue(sawMissingTmux)

        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.tmuxExecutablePath = "/opt/homebrew/bin/tmux"
        }
        await harness.model.saveAndConnect()

        let didCheckAgain = await waitUntil {
            harness.model.sessionDiscovery(for: server.id).tmux.sessionNames == ["base"]
        }
        XCTAssertTrue(didCheckAgain)
        let targets = await discoverer.targets()
        XCTAssertEqual(targets.last?.server.tmuxExecutablePath, "/opt/homebrew/bin/tmux")
    }

    func testEditServerIgnoresALateResultFromTheOldSessionCheck() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let discoverer = FirstSuspendingTmuxSessionDiscoverer(laterNames: ["new"])
        let harness = makeRootModelHarness(
            servers: [server],
            identities: [passwordBackedServer.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                await discoverer.discover(target)
            }
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        // The launch check, with the profile from before the edit, stays in flight.
        await discoverer.waitForFirstCall()

        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.host = "updated.example.com"
        }
        await harness.model.saveAndConnect()

        let didCheckAgain = await waitUntil {
            harness.model.sessionDiscovery(for: server.id).tmux.sessionNames == ["new"]
        }
        XCTAssertTrue(didCheckAgain)
        await discoverer.resumeFirst(with: ["old"])
        let showedOldResult = await waitUntil(timeout: 0.3) {
            harness.model.sessionDiscovery(for: server.id).tmux.sessionNames == ["old"]
        }
        XCTAssertFalse(showedOldResult)
    }

    func testEditServerChecksNoSessionsWhenTheSavedServerFailsToLoad() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let discoverer = RecordingTmuxSessionDiscoverer(results: [
            .success(["base"]),
            .success(["base"]),
        ])
        let harness = makeRootModelHarness(
            servers: [server],
            identities: [passwordBackedServer.identity],
            tmuxSessionDiscoverer: { target, _, _ in
                try await discoverer.discover(target)
            }
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        let didCheck = await waitUntil {
            harness.model.sessionDiscovery(for: server.id).tmux.sessionNames == ["base"]
        }
        XCTAssertTrue(didCheck)

        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.host = "updated.example.com"
            draft.password = "updated-password"
        }
        await harness.profileRepository.suspendNextLoad(
            thenThrow: ConnectionProfileRepositoryError.missingServer(server.id)
        )
        let saveTask = Task {
            await harness.model.saveAndConnect()
        }
        await harness.profileRepository.waitForSuspendedLoad()
        await harness.profileRepository.resumeSuspendedLoad()
        _ = await saveTask.value
        guard case .failed = harness.model.state else {
            return XCTFail("expected the reload after the save to fail")
        }

        // The library still has the old host, while the new password is saved.
        try await Task.sleep(for: .milliseconds(300))
        let checkedHosts = await discoverer.targets().map(\.server.host)
        XCTAssertEqual(checkedHosts, [server.host], "Only the launch check should reach a server.")
    }

    func testEditServerFromPasswordToNoneDeletesCredential() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.authenticationKind = .none
            draft.password = ""
        }

        await harness.model.saveAndConnect()

        XCTAssertEqual(harness.model.state, .library)
        let snapshot = try await harness.profileRepository.loadSnapshot()
        let identity = try XCTUnwrap(snapshot.identity(id: passwordBackedServer.identity.id))
        let savedCredential = try await harness.credentialStore.loadCredential(
            identityID: passwordBackedServer.identity.id
        )
        XCTAssertEqual(identity.authenticationKind, .none)
        XCTAssertNil(savedCredential)
    }

    func testEditServerFromPasswordToNoneRestoresCredentialWhenServerSaveFails() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.authenticationKind = .none
            draft.password = ""
        }
        await harness.profileRepository.failNextSaveServer(
            with: ConnectionProfileRepositoryError.missingServer(server.id)
        )

        await harness.model.saveAndConnect()

        let snapshot = try await harness.profileRepository.loadSnapshot()
        let identity = try XCTUnwrap(snapshot.identity(id: passwordBackedServer.identity.id))
        let savedCredential = try await harness.credentialStore.loadCredential(
            identityID: passwordBackedServer.identity.id
        )
        XCTAssertEqual(identity, passwordBackedServer.identity)
        XCTAssertEqual(savedCredential, .password("demo-password"))
    }

    func testEditServerRestoresIdentityAndCredentialWhenServerSaveFails() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [],
            identities: [passwordBackedServer.identity]
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.displayName = "Build Host Updated"
            draft.password = "updated-demo-password"
        }
        await harness.profileRepository.failNextSaveServer(
            with: ConnectionProfileRepositoryError.missingServer(server.id)
        )

        await harness.model.saveAndConnect()

        let snapshot = try await harness.profileRepository.loadSnapshot()
        let restoredIdentity = try XCTUnwrap(snapshot.identity(id: passwordBackedServer.identity.id))
        let restoredCredential = try await harness.credentialStore.loadCredential(
            identityID: passwordBackedServer.identity.id
        )
        XCTAssertEqual(restoredIdentity, passwordBackedServer.identity)
        XCTAssertEqual(restoredCredential, .password("demo-password"))
    }

    func testEditServerRefreshesIdleActiveSessionAuthBeforeAttach() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity],
            transportFactory: { target, trustedHostStore, _ in
                transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let originalSession = try XCTUnwrap(harness.model.activeSessions.first)
        let originalModel = harness.model.terminalRuntime(for: originalSession).tmuxModel

        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.host = "updated.example.com"
            draft.username = "deploy"
            draft.password = "updated-demo-password"
        }

        await harness.model.saveAndConnect()

        let refreshedSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
        XCTAssertEqual(refreshedSession.instanceID, originalSession.instanceID)
        XCTAssertEqual(refreshedSession.target.server.host, "updated.example.com")
        XCTAssertEqual(refreshedSession.target.server.username, "deploy")
        XCTAssertEqual(refreshedSession.target.sshAuth.username, "deploy")
        XCTAssertEqual(refreshedSession.target.sshAuth.credential, .password("updated-demo-password"))
        // A connecting model is not replaced by the edit (it would drop
        // the user's session); the refreshed target applies to the NEXT
        // runtime attempt.
        let refreshedModel = harness.model.terminalRuntime(for: refreshedSession).tmuxModel
        XCTAssertTrue(originalModel === refreshedModel)
        XCTAssertEqual(modelFactory.createdKeys.count, 1)

        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)
        let attachedTarget = try XCTUnwrap(transportFactory.targets.last)
        XCTAssertEqual(attachedTarget.server.host, "updated.example.com")
        XCTAssertEqual(attachedTarget.server.username, "deploy")
        XCTAssertEqual(attachedTarget.sshAuth.username, "deploy")
        XCTAssertEqual(attachedTarget.sshAuth.credential, .password("updated-demo-password"))
    }

    func testEditServerKeepsRunningAttachmentTargetPinnedToVisibleTerminal() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let attachmentFactory = RecordingAttachmentTransferServiceFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [passwordBackedServer.identity],
            attachmentTransferServiceFactory: attachmentFactory.factory,
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let originalSession = try XCTUnwrap(harness.model.activeSessions.first)
        let runningModel = harness.model.terminalRuntime(for: originalSession).tmuxModel
        await waitForConnecting(runningModel)

        await harness.model.beginEditServer(serverID: server.id)
        harness.model.updateDraft { draft in
            draft.host = "updated.example.com"
            draft.username = "deploy"
            draft.password = "updated-demo-password"
        }

        await harness.model.saveAndConnect()

        let refreshedSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(refreshedSession.target.server.host, "updated.example.com")
        XCTAssertEqual(refreshedSession.target.sshAuth.username, "deploy")
        XCTAssertTrue(runningModel === harness.model.terminalRuntime(for: refreshedSession).tmuxModel)

        let entry = try XCTUnwrap(harness.model.activeTerminalScreenEntries.first)
        _ = entry.attachmentTransferServiceFactory()

        let attachmentTarget = try XCTUnwrap(attachmentFactory.targets.last)
        XCTAssertEqual(attachmentTarget.server.host, server.host)
        XCTAssertEqual(attachmentTarget.server.username, server.username)
        XCTAssertEqual(attachmentTarget.sshAuth.username, server.username)
        XCTAssertEqual(attachmentTarget.sshAuth.credential, .password("demo-password"))
    }

    func testEditWorkspaceSavesSessionWithoutOpeningTerminalOrChangingLastOpenedTime() async throws {
        let lastOpenedAt = Date(timeIntervalSince1970: 500)
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(
            serverID: server.id,
            sessionName: "base",
            lastOpenedAt: lastOpenedAt
        )
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.beginEditWorkspace(serverID: server.id, workspaceID: workspace.id)
        harness.model.updateDraft { draft in
            draft.sessionName = "logs"
        }

        await harness.model.saveAndConnect()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(harness.model.activeSessions, [])
        let snapshot = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.sessionName), ["logs"])
        XCTAssertEqual(snapshot.workspaces.first?.lastOpenedAt, lastOpenedAt)
    }

    func testEditActiveWorkspaceRefreshesScreenPresentationWithoutReplacingModel() async throws {
        // Pinned on this device, as settings saved before tmux options are.
        let settings = TerminalSettings(fontSize: 13, theme: .voicemuxLight, overriddenKeys: [.fontSize, .theme])
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            settings: settings,
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let sessionBeforeEdit = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: sessionBeforeEdit).tmuxModel
        XCTAssertEqual(harness.model.activeTerminalScreenEntries.first?.presentation.sessionName, "base")

        await harness.model.beginEditWorkspace(serverID: server.id, workspaceID: workspace.id)
        harness.model.updateDraft { draft in
            draft.sessionName = "logs"
        }

        await harness.model.saveAndConnect()

        let sessionAfterEdit = try XCTUnwrap(harness.model.activeSessions.first)
        let entry = try XCTUnwrap(harness.model.activeTerminalScreenEntries.first)
        XCTAssertEqual(sessionAfterEdit.instanceID, sessionBeforeEdit.instanceID)
        XCTAssertTrue(entry.runtime.tmuxModel === terminalModel)
        XCTAssertEqual(entry.presentation.workspaceID, workspace.id)
        XCTAssertEqual(entry.presentation.sessionName, "logs")
        XCTAssertEqual(entry.presentation.terminalTheme, settings.theme)
        XCTAssertEqual(sessionAfterEdit.target.workspace.sessionName, "logs")
    }

    func testConnectMultipleWorkspacesKeepsBothActiveWhileReturningToLibrary() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let harness = makeRootModelHarness(servers: [server], workspaces: [base, logs])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.showLibrary()
        await harness.model.connect(to: logs.id)

        XCTAssertEqual(Set(harness.model.activeSessions.map(\.id)), Set([base.id, logs.id]))
        XCTAssertEqual(harness.model.state, .terminal(logs.id))

        await harness.model.showLibrary()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertEqual(Set(harness.model.activeSessions.map(\.id)), Set([base.id, logs.id]))

        harness.model.showActiveSession(base.id)

        XCTAssertEqual(harness.model.state, .terminal(base.id))
    }

    func testConnectInstallsTerminalModelForActiveAttempt() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let key = TerminalRuntimeAttemptKey(session: session)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel

        XCTAssertTrue(harness.model.hasTerminalRuntime(for: session))
        XCTAssertEqual(modelFactory.createdKeys, [key])
        XCTAssertTrue(terminalModel === modelFactory.createdModels[key])
    }

    func testConnectUsesLinkedPasswordIdentity() async throws {
        let identity = SSHIdentity(
            name: "Deploy Password",
            authenticationKind: .password
        )
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder",
            identityID: identity.id
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [identity]
        )
        try await harness.credentialStore.saveCredential(.password("identity-secret"), identityID: identity.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(session.target.sshAuth.credential, .password("identity-secret"))
        XCTAssertEqual(session.target.sshAuth.identityID, identity.id)
        XCTAssertEqual(session.target.sshAuth.displayLabel, "Deploy Password")
    }

    func testNewWorkspaceUsesLinkedPasswordIdentity() async throws {
        let identity = SSHIdentity(
            name: "Deploy Password",
            authenticationKind: .password
        )
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder",
            identityID: identity.id
        )
        let harness = makeRootModelHarness(servers: [server], identities: [identity])
        try await harness.credentialStore.saveCredential(.password("identity-secret"), identityID: identity.id)

        await harness.model.load()
        harness.model.beginNewWorkspace(for: server.id)
        harness.model.updateDraft { draft in
            draft.sessionName = "logs"
        }

        await harness.model.saveAndConnect()

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(session.target.workspace.sessionName, "logs")
        XCTAssertEqual(session.target.sshAuth.credential, .password("identity-secret"))
        XCTAssertEqual(session.target.sshAuth.identityID, identity.id)
    }

    func testConnectUsesLinkedNoneIdentity() async throws {
        let identity = SSHIdentity(
            name: "Tailscale Node",
            authenticationKind: .none
        )
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder",
            identityID: identity.id
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [identity]
        )
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(session.target.sshAuth.credential, .none)
        XCTAssertEqual(session.target.sshAuth.identityID, identity.id)
        XCTAssertEqual(session.target.sshAuth.displayLabel, "Tailscale Node")
        let savedCredential = try await harness.credentialStore.loadCredential(identityID: identity.id)
        XCTAssertNil(savedCredential)
    }

    func testActiveTerminalScreenEntriesPairSessionsWithExactAttemptModels() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [base, logs],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.connect(to: logs.id)

        let entries = harness.model.activeTerminalScreenEntries
        XCTAssertEqual(entries.map(\.id), harness.model.activeSessions.map(\.id))
        XCTAssertEqual(entries.map(\.instanceID), harness.model.activeSessions.map(\.instanceID))

        for (entry, session) in zip(entries, harness.model.activeSessions) {
            let key = TerminalRuntimeAttemptKey(session: session)
            let recordedModel = try XCTUnwrap(modelFactory.createdModels[key])

            XCTAssertEqual(entry.runtimeAttemptKey, key)
            XCTAssertTrue(entry.runtime.tmuxModel === recordedModel)
            XCTAssertEqual(entry.presentation.workspaceID, session.target.workspace.id)
            XCTAssertEqual(entry.presentation.sessionName, session.target.workspace.sessionName)
            XCTAssertEqual(entry.presentation.terminalTheme, session.target.terminalSettings.theme)
        }
    }

    func testShowLibraryKeepsOwnedTerminalModelsAlive() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel

        await harness.model.showLibrary()

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.terminalRuntime(for: session).tmuxModel === terminalModel)
    }

    func testDisconnectActiveSessionStopsOwnedTerminalModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel
        await waitForConnecting(terminalModel)

        harness.model.disconnectActiveSession(workspace.id)

        XCTAssertFalse(harness.model.hasTerminalRuntime(for: session))
        XCTAssertEqual(harness.model.state, .library)
        await waitForStopped(terminalModel)
    }

    func testAppLifecyclePhaseForegroundReportsDisconnectedModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel
        await waitForConnecting(terminalModel)

        // Disconnect outside the terminal screen so the root's
        // auto-reconnect policy does not replace the model.
        await harness.model.showLibrary()
        await terminalModel.session?.disconnect()
        let didDetach = await waitUntil(timeout: 5) {
            if case .detached = terminalModel.session?.state { return true }
            return false
        }
        XCTAssertTrue(didDetach)

        // Foreground re-reports the disconnected state with the
        // foreground source so the root's policy can act on it.
        modelFactory.clearRecordedUpdates()
        harness.model.handleAppLifecyclePhase(.active)
        let foregroundReports = modelFactory.recordedUpdates.filter {
            $0.source == .foreground
        }
        XCTAssertEqual(foregroundReports.count, 1)
        XCTAssertNotNil(foregroundReports.first?.state.disconnectedReason)
    }

    func testAppLifecyclePhaseDoesNotInventForegroundStateForConnectingModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        harness.model.handleAppLifecyclePhase(.active)
        await harness.model.connect(to: workspace.id)
        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel
        await waitForConnecting(terminalModel)

        modelFactory.clearRecordedUpdates()
        harness.model.handleAppLifecyclePhase(.active)
        XCTAssertTrue(modelFactory.recordedUpdates.allSatisfy {
            $0.source != .foreground
        })
    }

    func testAppLifecyclePhaseDoesNotForwardToReplacedTerminalModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let oldSession = try XCTUnwrap(harness.model.activeSessions.first)
        let oldModel = harness.model.terminalRuntime(for: oldSession).tmuxModel
        await waitForConnecting(oldModel)

        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)
        let newSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertNotEqual(newSession.instanceID, oldSession.instanceID)
        await waitForStopped(oldModel)

        modelFactory.clearRecordedUpdates()
        harness.model.handleAppLifecyclePhase(.active)
        XCTAssertTrue(modelFactory.recordedUpdates.allSatisfy {
            $0.instanceID != oldSession.instanceID
        })
    }

    func testReconnectStopsOldAttemptModelAndInstallsNewAttemptModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let oldSession = try XCTUnwrap(harness.model.activeSessions.first)
        let oldModel = harness.model.terminalRuntime(for: oldSession).tmuxModel
        await waitForConnecting(oldModel)

        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)

        let newSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertNotEqual(newSession.instanceID, oldSession.instanceID)
        XCTAssertFalse(harness.model.hasTerminalRuntime(for: oldSession))
        XCTAssertTrue(harness.model.hasTerminalRuntime(for: newSession))
        await waitForStopped(oldModel)
        XCTAssertTrue(harness.model.hasTerminalRuntime(for: newSession))
        XCTAssertEqual(
            modelFactory.createdKeys,
            [TerminalRuntimeAttemptKey(session: oldSession), TerminalRuntimeAttemptKey(session: newSession)]
        )
    }

    /// tmux keeps no kitty image data, so a reconnect's new model must start from the old controller's uploads.
    func testReconnectHandsThePreviousControllerToTheNewModelForItsKittyImages() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let oldSession = try XCTUnwrap(harness.model.activeSessions.first)
        let oldModel = harness.model.terminalRuntime(for: oldSession).tmuxModel
        let oldController = try XCTUnwrap(oldModel.session?.controller)
        await waitForConnecting(oldModel)

        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)

        XCTAssertEqual(modelFactory.kittyImageSources.count, 2)
        XCTAssertNil(modelFactory.kittyImageSources.first ?? nil, "a first connect has no images to take")
        XCTAssertTrue((modelFactory.kittyImageSources.last ?? nil) === oldController)
    }

    func testRepeatedConnectToSameWorkspaceStopsOldAttemptModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let oldSession = try XCTUnwrap(harness.model.activeSessions.first)
        let oldModel = harness.model.terminalRuntime(for: oldSession).tmuxModel
        await waitForConnecting(oldModel)

        await harness.model.connect(to: workspace.id)

        let newSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertNotEqual(newSession.instanceID, oldSession.instanceID)
        XCTAssertFalse(harness.model.hasTerminalRuntime(for: oldSession))
        XCTAssertTrue(harness.model.hasTerminalRuntime(for: newSession))
        await waitForStopped(oldModel)
    }

    func testDeleteWorkspaceStopsOwnedTerminalModel() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel
        await waitForConnecting(terminalModel)

        await harness.model.deleteWorkspace(workspace.id)

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertFalse(harness.model.hasTerminalRuntime(for: session))
        await waitForStopped(terminalModel)
    }

    func testDeleteServerStopsAssociatedTerminalModels() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [base, logs],
            identities: [passwordBackedServer.identity],
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialStore.saveCredential(
            .password("secret"),
            identityID: passwordBackedServer.identity.id
        )

        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.connect(to: logs.id)
        let sessions = harness.model.activeSessions

        await harness.model.deleteServer(server.id)

        XCTAssertEqual(harness.model.state, .library)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)
        XCTAssertTrue(sessions.allSatisfy { !harness.model.hasTerminalRuntime(for: $0) })
        let snapshot = try await harness.profileRepository.loadSnapshot()
        let credential = try await harness.credentialStore.loadCredential(
            identityID: passwordBackedServer.identity.id
        )
        XCTAssertTrue(snapshot.identities.isEmpty)
        XCTAssertNil(credential)
    }

    func testFailedSettingsSaveKeepsActiveTerminalAndPreviousSettings() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let transportFactory = RecordingRootTransportFactory()
        let modelFactory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            settingsRepository: FailingSaveTerminalSettingsRepository(),
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            },
            terminalScreenModelFactory: modelFactory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let session = try XCTUnwrap(harness.model.activeSessions.first)
        let terminalModel = harness.model.terminalRuntime(for: session).tmuxModel
        await waitForConnecting(terminalModel)
        let previousSettings = harness.model.terminalSettings

        await harness.model.updateTerminalSettings { settings in
            settings.fontSize = 19
        }

        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
        XCTAssertEqual(harness.model.terminalSettings, previousSettings)
        XCTAssertEqual(harness.model.activeSessions.map(\.id), [workspace.id])
        XCTAssertEqual(harness.model.activeTerminalScreenEntries.map(\.id), [workspace.id])
        XCTAssertTrue(harness.model.hasTerminalRuntime(for: session))
        XCTAssertTrue(harness.model.terminalRuntime(for: session).tmuxModel === terminalModel)
        XCTAssertNotNil(terminalModel.session)
        XCTAssertTrue(harness.model.terminalSettingsSaveFailed)

        harness.model.dismissTerminalSettingsSaveFailure()

        XCTAssertFalse(harness.model.terminalSettingsSaveFailed)
    }

    func testRuntimeDisconnectMarksActiveSessionDisconnected() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        await harness.model.showLibrary()

        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "tmux transport write failed: closed"
        )

        let outcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .disconnected(reason),
                source: .runtime
            )
        )

        XCTAssertEqual(outcome, .applied(.disconnected(reason)))
        XCTAssertEqual(harness.model.activeSessions.first?.runtimeState, .disconnected(reason))
        XCTAssertEqual(harness.model.state, .library)
    }

    /// A connection the check after a network path change closed reconnects at once, saying why, in the session's
    /// state and in the log, rather than as a plain loss or after the keepalive gives up.
    func testAPathChangeCloseReconnectsAndLogsItsCause() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        _ = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .disconnected(TerminalDisconnectReason(
                    kind: .transportIO,
                    message: "the network changed and the server stopped answering",
                    closedForPathChange: true
                )),
                source: .runtime
            )
        )

        XCTAssertEqual(harness.model.activeSessions.first?.runtimeState, .reconnecting(.pathChange))
        store.flush()
        let text = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(text.contains(" info reconnect begin session="), text)
        XCTAssertTrue(text.contains(" source=path_change"), text)
    }

    /// A session that couldn't reach its server while the phone was offline says so, and reconnects by itself once
    /// the network is back, rather than waiting for a tap.
    func testASessionLostOfflineSaysSoAndReconnectsWhenTheNetworkIsBack() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let networkPath = TestNetworkPath(isUsable: false)
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], networkPath: networkPath)
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)

        _ = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .disconnected(TerminalDisconnectReason(kind: .serverUnreachable, message: "connect failed")),
                source: .runtime
            )
        )
        guard case .disconnected(let reason)? = harness.model.activeSessions.first?.runtimeState else {
            return XCTFail("\(String(describing: harness.model.activeSessions.first?.runtimeState))")
        }
        XCTAssertTrue(reason.isOffline, "the reason doesn't say the phone was offline")

        let store = VoiceMuxLogger.shared.store
        store.clear()
        networkPath.becomeUsable()
        let reconnecting = await waitUntil {
            harness.model.activeSessions.first?.runtimeState == .reconnecting(.pathChange)
        }
        XCTAssertTrue(reconnecting, "\(String(describing: harness.model.activeSessions.first?.runtimeState))")
        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains(" source=path_change"), log)
    }

    func testRuntimeUpdateOutcomeReportsMissingSessionWithoutMutation() {
        let harness = makeRootModelHarness()
        let update = TerminalRuntimeStateUpdate(
            workspaceID: UUID(),
            instanceID: UUID(),
            state: .connected,
            source: .readiness
        )

        let outcome = harness.model.handleTerminalRuntimeStateUpdate(update)

        XCTAssertEqual(outcome, .missingSession)
        XCTAssertTrue(harness.model.activeSessions.isEmpty)
        XCTAssertEqual(harness.model.state, .loading)
    }

    func testConnectingRuntimeUpdatePreservesReconnectingState() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)

        let outcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .connecting,
                source: .runtime
            )
        )

        XCTAssertEqual(outcome, .applied(.reconnecting(.manualButton)))
        XCTAssertEqual(harness.model.activeSessions.first?.runtimeState, .reconnecting(.manualButton))
    }

    func testTappingDisconnectedActiveSessionRecreatesTerminalRuntime() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        await harness.model.showLibrary()

        let oldInstanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "tmux transport disconnected after 2048 bytes"
        )
        harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: oldInstanceID,
                state: .disconnected(reason),
                source: .runtime
            )
        )

        harness.model.showActiveSession(workspace.id)

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertNotEqual(session.instanceID, oldInstanceID)
        XCTAssertEqual(session.runtimeState, .reconnecting(.activeSessionTap))
        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
    }

    /// VoiceMux creates a tmux session only when asked: opening a saved one and reconnecting attach, Restart creates.
    func testOnlyRestartCreatesASavedSession() async throws {
        let pair = makePasswordBackedServer()
        let workspace = SavedWorkspace(serverID: pair.server.id, sessionName: "base")
        let factory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            workspaces: [workspace],
            identities: [pair.identity],
            terminalScreenModelFactory: factory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        await harness.model.connect(to: workspace.id)
        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)
        harness.model.reconnectActiveSession(workspace.id, source: .restart)
        harness.model.reconnectActiveSession(workspace.id, source: .transportLoss)

        XCTAssertEqual(factory.createdTargets.map(\.opening), [.attach, .attach, .create, .attach])
    }

    func testNewSessionCreatesTheSession() async throws {
        let pair = makePasswordBackedServer()
        let factory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [pair.server],
            identities: [pair.identity],
            terminalScreenModelFactory: factory.factory
        )
        try await harness.credentialHelper.savePassword("secret", for: pair.server.id)
        await harness.model.load()

        XCTAssertTrue(harness.model.beginNewWorkspace(for: pair.server.id))
        harness.model.updateDraft { $0.sessionName = "fresh" }
        _ = await harness.model.saveAndConnect()

        XCTAssertEqual(factory.createdTargets.map(\.opening), [.create])
        XCTAssertEqual(factory.createdTargets.first?.workspace.sessionName, "fresh")
    }

    func testTrustHostKeyUpdatesTrustAndReconnectsActiveSession() async throws {
        let pair = makePasswordBackedServer()
        let server = pair.server
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            identities: [pair.identity]
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        try saveTrustedHostIdentity(
            TrustedHostIdentity(
                serverID: server.id,
                host: server.host,
                keyType: "ssh-ed25519",
                openSSHPublicKey: "ssh-ed25519 trusted",
                trustedAt: Date(timeIntervalSince1970: 1)
            ),
            root: harness.trustedHostRoot
        )
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let oldSession = try XCTUnwrap(harness.model.activeSessions.first)
        let challenge = SSHHostKeyTrustChallenge(
            kind: .changed,
            serverID: server.id,
            host: server.host,
            trustedKeyType: "ssh-ed25519",
            trustedOpenSSHPublicKey: "ssh-ed25519 trusted",
            receivedKeyType: "ecdsa-sha2-nistp256",
            receivedOpenSSHPublicKey: "ecdsa-sha2-nistp256 cmVjZWl2ZWQ="
        )
        let reason = TerminalDisconnectReason(
            kind: .hostKey,
            message: "host key changed",
            hostKeyChallenge: challenge
        )
        _ = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: oldSession.instanceID,
                state: .disconnected(reason),
                source: .runtime
            )
        )

        harness.model.trustHostKeyAndReconnect(workspace.id)

        let identities = try loadTrustedHostIdentities(root: harness.trustedHostRoot)
        XCTAssertEqual(identities.count, 1)
        XCTAssertEqual(identities[0].serverID, server.id)
        XCTAssertEqual(identities[0].keyType, "ecdsa-sha2-nistp256")
        XCTAssertEqual(
            identities[0].openSSHPublicKey,
            "ecdsa-sha2-nistp256 cmVjZWl2ZWQ="
        )

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertNotEqual(session.instanceID, oldSession.instanceID)
        XCTAssertEqual(session.runtimeState, .reconnecting(.manualButton))
        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
    }

    func testAutomaticTransportReconnectIsBoundedUntilManualReconnect() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let firstInstanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "tmux transport ended: closed"
        )
        let firstOutcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: firstInstanceID,
                state: .disconnected(reason),
                source: .runtime
            )
        )

        var session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(
            firstOutcome,
            .automaticReconnectStarted(source: .transportLoss, state: .disconnected(reason))
        )
        XCTAssertNotEqual(session.instanceID, firstInstanceID)
        XCTAssertEqual(session.runtimeState, .reconnecting(.transportLoss))
        XCTAssertTrue(session.automaticReconnectAttemptedSources.contains(.transportLoss))

        let secondInstanceID = session.instanceID
        let secondOutcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: secondInstanceID,
                state: .disconnected(reason),
                source: .runtime
            )
        )

        session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(
            secondOutcome,
            .automaticReconnectSkipped(source: .transportLoss, state: .disconnected(reason))
        )
        XCTAssertEqual(session.instanceID, secondInstanceID)
        XCTAssertEqual(session.runtimeState, .disconnected(reason))
    }

    func testForegroundDisconnectRequestsForegroundReconnect() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "tmux transport unavailable after foreground"
        )
        let outcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .disconnected(reason),
                source: .foreground
            )
        )

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(
            outcome,
            .automaticReconnectStarted(source: .foreground, state: .disconnected(reason))
        )
        XCTAssertNotEqual(session.instanceID, instanceID)
        XCTAssertEqual(session.runtimeState, .reconnecting(.foreground))
        XCTAssertTrue(session.automaticReconnectAttemptedSources.contains(.foreground))
    }

    func testReadinessDisconnectDoesNotRequestAutomaticReconnect() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "readiness observed disconnected"
        )
        let outcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: instanceID,
                state: .disconnected(reason),
                source: .readiness
            )
        )

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(outcome, .applied(.disconnected(reason)))
        XCTAssertEqual(session.instanceID, instanceID)
        XCTAssertEqual(session.runtimeState, .disconnected(reason))
        XCTAssertTrue(session.automaticReconnectAttemptedSources.isEmpty)
    }

    func testRuntimeStateReportTrackerReportsForegroundDisconnectAfterRuntimeDisconnect() {
        var tracker = TerminalRuntimeStateReportTracker()
        let reason = TerminalDisconnectReason(
            kind: .transportIO,
            message: "tmux transport ended: closed"
        )
        let disconnectedState = TerminalRuntimeState.disconnected(reason)

        XCTAssertTrue(tracker.shouldReport(state: .connecting, source: .readiness))
        XCTAssertFalse(tracker.shouldReport(state: .connecting, source: .foreground))
        XCTAssertTrue(tracker.shouldReport(state: disconnectedState, source: .runtime))
        XCTAssertFalse(tracker.shouldReport(state: disconnectedState, source: .readiness))
        XCTAssertTrue(tracker.shouldReport(state: disconnectedState, source: .foreground))
        XCTAssertFalse(tracker.shouldReport(state: disconnectedState, source: .foreground))
        XCTAssertFalse(tracker.shouldReport(state: disconnectedState, source: .runtime))
    }

    func testNonAutomaticDisconnectReasonsDoNotAutoReconnect() async throws {
        let reasons = [
            TerminalDisconnectReason(kind: .authentication, message: "permission denied"),
            TerminalDisconnectReason(kind: .hostKey, message: "host key changed"),
            TerminalDisconnectReason(kind: .profile, message: "invalid profile"),
            TerminalDisconnectReason(kind: .remoteExit, message: "remote exited"),
            TerminalDisconnectReason(kind: .runtime, message: "runtime rejected output"),
            TerminalDisconnectReason(kind: .userClosed, message: "closed by user"),
            TerminalDisconnectReason(kind: .unknown, message: "unknown failure"),
        ]

        for reason in reasons {
            let server = SavedServer(
                displayName: "Build Host",
                host: "build.example.test",
                username: "builder"
            )
            let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
            let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
            try await harness.credentialHelper.savePassword("secret", for: server.id)
            await harness.model.load()
            await harness.model.connect(to: workspace.id)

            let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
            harness.model.handleTerminalRuntimeStateUpdate(
                TerminalRuntimeStateUpdate(
                    workspaceID: workspace.id,
                    instanceID: instanceID,
                    state: .disconnected(reason),
                    source: .runtime
                )
            )

            let session = try XCTUnwrap(harness.model.activeSessions.first)
            XCTAssertEqual(session.instanceID, instanceID, "\(reason.kind)")
            XCTAssertEqual(session.runtimeState, .disconnected(reason), "\(reason.kind)")
            XCTAssertTrue(session.automaticReconnectAttemptedSources.isEmpty, "\(reason.kind)")
            XCTAssertEqual(harness.model.state, .terminal(workspace.id), "\(reason.kind)")
        }
    }

    func testStaleRuntimeFailureCallbackAfterReconnectIsIgnored() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let oldInstanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)
        let newInstanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        XCTAssertNotEqual(newInstanceID, oldInstanceID)

        let outcome = harness.model.handleTerminalRuntimeStateUpdate(
            TerminalRuntimeStateUpdate(
                workspaceID: workspace.id,
                instanceID: oldInstanceID,
                state: .disconnected(
                    TerminalDisconnectReason(
                        kind: .transportIO,
                        message: "stale tmux transport write failed: closed"
                    )
                ),
                source: .runtime
            )
        )

        let session = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(outcome, .staleInstance(current: newInstanceID, stale: oldInstanceID))
        XCTAssertEqual(session.instanceID, newInstanceID)
        XCTAssertEqual(session.runtimeState, .reconnecting(.manualButton))
    }

    func testConnectPreparesTransportAndTerminalClaimsPreparedTransport() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let transportFactory = RecordingRootTransportFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            transportFactory: { target, trustedHostStore, sshConnectionPool in
                _ = sshConnectionPool
                return transportFactory.makeTransport(
                    target: target,
                    trustedHostStore: trustedHostStore
                )
            }
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let prepared = await waitUntil {
            transportFactory.events.contains { event in
                if case .prepared = event { return true }
                return false
            }
        }
        XCTAssertTrue(prepared)

        // The activation's model claimed the prepared transport (eager
        // connect): exactly one transport exists, and a later request
        // for the same target must create a fresh one because the pool
        // was consumed.
        let target = try XCTUnwrap(harness.model.activeSessions.first?.target)
        let createdID = try XCTUnwrap(transportFactory.createdIDs.last)
        XCTAssertEqual(transportFactory.createdIDs.count, 1)

        let fresh = harness.model.makeTransport(for: target)
        let freshTransport = try XCTUnwrap(fresh as? RecordingRootTmuxControlTransport)
        XCTAssertNotEqual(freshTransport.id, createdID)
    }

    func testDisconnectSelectedSessionSelectsRemainingRuntimeSession() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let harness = makeRootModelHarness(servers: [server], workspaces: [base, logs])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.connect(to: logs.id)

        harness.model.disconnectActiveSession(logs.id)

        XCTAssertEqual(harness.model.state, .terminal(base.id))
        XCTAssertEqual(harness.model.activeSessions.map(\.id), [base.id])
    }

    func testDisconnectSelectedSessionSelectsNextInDisplayedOrder() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let zeta = SavedWorkspace(serverID: server.id, sessionName: "zeta")
        let mid = SavedWorkspace(serverID: server.id, sessionName: "mid")
        let alpha = SavedWorkspace(serverID: server.id, sessionName: "alpha")
        let harness = makeRootModelHarness(servers: [server], workspaces: [zeta, mid, alpha])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: zeta.id)
        await harness.model.connect(to: mid.id)
        await harness.model.connect(to: alpha.id)
        harness.model.showActiveSession(mid.id)

        harness.model.disconnectActiveSession(mid.id)

        // Displayed order is most-recent-first: [alpha, mid, zeta].
        // The session taking mid's display position is zeta.
        XCTAssertEqual(harness.model.state, .terminal(zeta.id))
    }

    func testUpdateTerminalSettingsPersistsSettings() async throws {
        let harness = makeRootModelHarness()
        await harness.model.load()
        let updated = TerminalSettings(fontSize: 18, theme: .voicemuxLight)

        await harness.model.updateTerminalSettings { settings in
            settings = updated
        }

        // What the edit changed is pinned on this device.
        var expected = updated
        expected.overriddenKeys = [.fontSize, .theme]
        XCTAssertEqual(harness.model.terminalSettings, expected)
        let savedSettings = try await harness.settingsRepository.loadSettings()
        XCTAssertEqual(savedSettings, expected)
    }

    func testUpdateTerminalSettingsRefreshesActiveSessionModelsWithoutReplacingRuntimeAttempt() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        let factory = RecordingTerminalScreenModelFactory()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [workspace],
            settings: TerminalSettings(fontSize: nil, theme: .voicemuxDark),
            terminalScreenModelFactory: factory.factory
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)

        await harness.model.load()
        await harness.model.connect(to: workspace.id)

        let originalSession = try XCTUnwrap(harness.model.activeSessions.first)
        let originalKey = TerminalRuntimeAttemptKey(session: originalSession)
        let originalModel = try XCTUnwrap(factory.createdModels[originalKey])
        let updated = TerminalSettings(
            fontSize: nil,
            theme: .voicemuxLight,
            zoomMultipaneWindowsByDefault: true,
            // The keys this edit changes, which it pins on this device.
            overriddenKeys: [.theme, .zoomMultipane]
        )

        await harness.model.updateTerminalSettings { settings in
            settings = updated
        }

        let refreshedSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(refreshedSession.instanceID, originalSession.instanceID)
        XCTAssertEqual(refreshedSession.target.terminalSettings, updated)
        XCTAssertTrue(harness.model.hasTerminalRuntime(for: refreshedSession))
        XCTAssertTrue(originalModel === harness.model.terminalRuntime(for: refreshedSession).tmuxModel)
        XCTAssertEqual(
            harness.model.activeTerminalScreenEntries.first?.presentation.terminalTheme,
            updated.theme
        )

        var rsaUpdated = updated
        rsaUpdated.allowInsecureRSAHostKeys = true
        await harness.model.updateTerminalSettings { settings in
            settings = rsaUpdated
        }

        let rsaRefreshedSession = try XCTUnwrap(harness.model.activeSessions.first)
        XCTAssertEqual(rsaRefreshedSession.instanceID, originalSession.instanceID)
        XCTAssertEqual(rsaRefreshedSession.target.terminalSettings, rsaUpdated)
        XCTAssertTrue(originalModel === harness.model.terminalRuntime(for: rsaRefreshedSession).tmuxModel)

        var toolbarUpdated = rsaUpdated
        toolbarUpdated.toolbarKeys = TerminalToolbarKeys(
            first: .pageDown,
            second: .control,
            third: .home
        )
        await harness.model.updateTerminalSettings { settings in
            settings = toolbarUpdated
        }

        let toolbarRefreshedSession = try XCTUnwrap(harness.model.activeSessions.first)
        let toolbarEntry = try XCTUnwrap(harness.model.activeTerminalScreenEntries.first)
        XCTAssertEqual(toolbarRefreshedSession.instanceID, originalSession.instanceID)
        XCTAssertEqual(toolbarEntry.runtimeAttemptKey, originalKey)
        XCTAssertEqual(
            toolbarEntry.presentation.toolbarItems.map(\.action),
            toolbarUpdated.toolbarKeys.values.map { .key($0) }
        )
        XCTAssertTrue(originalModel === harness.model.terminalRuntime(for: toolbarRefreshedSession).tmuxModel)
        XCTAssertEqual(factory.createdKeys, [originalKey])
        let savedSettings = try await harness.settingsRepository.loadSettings()
        XCTAssertEqual(savedSettings, toolbarUpdated)
    }

    // MARK: - Agent

    func testScenePhaseBackgroundEndsTextConversation() async throws {
        let harness = makeRootModelHarness()
        await harness.model.load()
        await harness.model.agent.launch(mode: .text)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")

        harness.model.handleAppLifecyclePhase(.background)
        XCTAssertEqual(harness.model.agent.presentation, .hidden, "No end line flashes on the way back")

        let ended = await waitUntil {
            harness.model.agent.phase == .ended(reason: "App went to the background")
        }
        XCTAssertTrue(ended, "phase is \(harness.model.agent.phase)")
        XCTAssertEqual(harness.agentTransports.created.first?.endCount, 1)
        XCTAssertEqual(harness.model.agent.presentation, .hidden)
    }

    func testScenePhaseBackgroundLeavesVoiceConversation() async throws {
        let harness = makeRootModelHarness()
        await harness.model.load()
        await harness.model.agent.launch(mode: .voice)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")

        harness.model.handleAppLifecyclePhase(.background)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(harness.model.agent.phase, .live)
        XCTAssertEqual(harness.agentTransports.created.first?.endCount, 0)
    }

    /// Goes live on start; on "host" the host server holds `host_run` call t9 for approval.
    private static let mcpApprovalScript = AgentScript(steps: [
        .init(on: .start, emit: [.phase(.live)]),
        .init(on: .text, match: "host", emit: [
            .mcpApproval(id: "t9", name: "host_run", arguments: .object([
                "target": .string("work:1"), "command": .string("make deploy"),
            ])),
        ]),
    ])

    private static let hostServerConfiguration = AgentConfiguration(
        agentID: "test-agent", tokenEndpoint: nil, voiceEnabled: true, hostServerName: "mac-mini"
    )

    /// Voice: nothing in the app pauses or ends a voice conversation in the background (only a text one ends, the
    /// plan 02 rule), so an MCP approval that arrives meanwhile is queued as it arrives and its card is up,
    /// waiting, when the app returns; Run then answers the host server.
    func testMCPApprovalShownAfterReturningToForeground() async throws {
        let harness = makeRootModelHarness(agentConfiguration: Self.hostServerConfiguration, agentScript: Self.mcpApprovalScript)
        await harness.model.load()
        await harness.model.agent.launch(mode: .voice)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")

        harness.model.handleAppLifecyclePhase(.background)
        await harness.model.agent.send("host")
        harness.model.handleAppLifecyclePhase(.active)

        XCTAssertEqual(harness.model.agent.phase, .live)
        let record = try XCTUnwrap(harness.model.agent.toolRecord("mcp:t9"))
        let cards = harness.model.approvalCards
        XCTAssertEqual(cards.state(for: record), .pending)
        XCTAssertEqual(cards.content(for: "mcp:t9")?.location, "in work:1 on mac-mini via host server")
        XCTAssertEqual(harness.model.approvalCoordinator.reviewRequest?.id, "mcp:t9")

        await harness.model.approvalCoordinator.approve(AgentApprovalCoordinator.Expected(
            try XCTUnwrap(harness.model.approvals.pending.first)))
        XCTAssertEqual(harness.agentTransports.created.first?.mcpApprovals, ["t9": true])
    }

    /// Text: a text conversation ends when the app goes to the background (plan 02), so an MCP approval waiting
    /// in it shows cancelled on return and the host server is never answered.
    func testMCPApprovalInATextConversationIsCancelledByTheBackground() async throws {
        let harness = makeRootModelHarness(agentConfiguration: Self.hostServerConfiguration, agentScript: Self.mcpApprovalScript)
        await harness.model.load()
        await harness.model.agent.launch(mode: .text)
        await harness.model.agent.send("host")
        XCTAssertEqual(harness.model.approvals.pending.map(\.id), ["mcp:t9"])

        harness.model.handleAppLifecyclePhase(.background)
        let ended = await waitUntil { harness.model.agent.phase == .ended(reason: "App went to the background") }
        XCTAssertTrue(ended)
        harness.model.handleAppLifecyclePhase(.active)

        let record = try XCTUnwrap(harness.model.agent.toolRecord("mcp:t9"))
        XCTAssertEqual(harness.model.approvalCards.state(for: record), .cancelled)
        XCTAssertTrue(harness.model.approvals.pending.isEmpty)
        XCTAssertEqual(harness.agentTransports.created.first?.mcpApprovals, [:])
    }

#if DEBUG
    func testScenePhaseBackgroundFinishesDictation() async throws {
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: GhosttyDebugComposerDictationBackend(
                    configuration: GhosttyDebugComposerDictationConfiguration(transcript: "list the panes")
                ),
                authorizationClient: .debugAuthorized
            )
        )
        let harness = makeRootModelHarness(composer: composer)
        await harness.model.load()
        composer.draft = "Please"
        composer.startDictation()
        let recording = await waitUntil { composer.dictationController.phase == .recording }
        XCTAssertTrue(recording)

        harness.model.handleAppLifecyclePhase(.background)

        let finished = await waitUntil { !composer.isDictating }
        XCTAssertTrue(finished, "dictation keeps recording in the background")
        XCTAssertEqual(composer.draft, "Please list the panes", "what was heard stays in the draft")
    }
#endif

    func testAgentLaunchFailsWithoutConfiguredAgent() async throws {
        let harness = makeRootModelHarness(agentConfiguration: nil)
        await harness.model.load()

        await harness.model.agent.launch(mode: .text)

        XCTAssertEqual(
            harness.model.agent.phase,
            .failed(message: AgentConfigurationError.missingAgent.localizedDescription)
        )
        XCTAssertTrue(harness.agentTransports.created.isEmpty)
    }

    func testReloadAgentConfigurationPicksUpSavedAgent() async throws {
        let harness = makeRootModelHarness(agentConfiguration: nil)
        await harness.model.load()
        XCTAssertNil(harness.model.agentConfiguration)
        let saved = AgentConfiguration(agentID: "saved-agent", tokenEndpoint: nil, voiceEnabled: false)
        try await harness.agentCredentialStore.save(saved, appSecret: nil)

        await harness.model.reloadAgentConfiguration()
        await harness.model.agent.launch(mode: .text)

        XCTAssertEqual(harness.model.agentConfiguration, saved)
        XCTAssertEqual(harness.agentTransports.configurations, [saved])
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")
    }

    func testSaveAgentConfigurationPersistsAndReloads() async throws {
        let harness = makeRootModelHarness(agentConfiguration: nil)
        await harness.model.load()
        let hadSecretBefore = await harness.model.hasStoredAgentSecret()
        XCTAssertFalse(hadSecretBefore)
        let saved = AgentConfiguration(
            agentID: "settings-agent",
            tokenEndpoint: URL(string: "https://example.test/token"),
            voiceEnabled: true
        )

        try await harness.model.saveAgentConfiguration(saved, secret: .set("s3cret"))

        XCTAssertEqual(harness.model.agentConfiguration, saved)
        let stored = try await harness.agentCredentialStore.loadConfiguration()
        XCTAssertEqual(stored, saved)
        let storedSecret = try await harness.agentCredentialStore.appSecret()
        XCTAssertEqual(storedSecret, "s3cret")
        let hasSecretAfter = await harness.model.hasStoredAgentSecret()
        XCTAssertTrue(hasSecretAfter)
    }

    func testAgentSecretEditKeepSetAndClear() async throws {
        let harness = makeRootModelHarness(agentConfiguration: nil)
        await harness.model.load()
        let saved = AgentConfiguration(agentID: "a", tokenEndpoint: nil, voiceEnabled: true)
        try await harness.model.saveAgentConfiguration(saved, secret: .set("first"))

        var edited = saved
        edited.voiceEnabled = false
        try await harness.model.saveAgentConfiguration(edited, secret: .keep)
        let kept = try await harness.agentCredentialStore.appSecret()
        XCTAssertEqual(kept, "first")
        XCTAssertEqual(harness.model.agentConfiguration, edited)

        try await harness.model.saveAgentConfiguration(edited, secret: .set("second"))
        let replaced = try await harness.agentCredentialStore.appSecret()
        XCTAssertEqual(replaced, "second")

        try await harness.model.saveAgentConfiguration(edited, secret: .clear)
        let cleared = try await harness.agentCredentialStore.appSecret()
        XCTAssertNil(cleared)
        let hasSecret = await harness.model.hasStoredAgentSecret()
        XCTAssertFalse(hasSecret)
    }

    func testRemoveAgentSecretKeepsStoredConfiguration() async throws {
        let harness = makeRootModelHarness(agentConfiguration: nil)
        await harness.model.load()
        let saved = AgentConfiguration(
            agentID: "kept-agent",
            tokenEndpoint: URL(string: "https://example.test/token"),
            voiceEnabled: false
        )
        try await harness.model.saveAgentConfiguration(saved, secret: .set("s3cret"))

        // Settings may hold half-edited fields; removing the secret must not save them.
        try await harness.model.removeAgentSecret()

        let stored = try await harness.agentCredentialStore.loadConfiguration()
        XCTAssertEqual(stored, saved)
        XCTAssertEqual(harness.model.agentConfiguration, saved)
        let secret = try await harness.agentCredentialStore.appSecret()
        XCTAssertNil(secret)
        let hasSecret = await harness.model.hasStoredAgentSecret()
        XCTAssertFalse(hasSecret)
    }

    func testAgentEndpointInputRequiresHTTPS() {
        XCTAssertEqual(AgentEndpointInput(text: ""), .none)
        XCTAssertEqual(AgentEndpointInput(text: "   "), .none)
        XCTAssertEqual(AgentEndpointInput(text: "http://example.test/t"), .invalid)
        XCTAssertEqual(AgentEndpointInput(text: "example.test/t"), .invalid)
        XCTAssertEqual(AgentEndpointInput(text: "https://"), .invalid)
        XCTAssertEqual(
            AgentEndpointInput(text: " HTTPS://example.test/t "),
            .valid(URL(string: "HTTPS://example.test/t")!)
        )
    }

    func testAgentContextStartsOnHomeAndPassesDynamicVariables() async throws {
        let harness = makeRootModelHarness()
        await harness.model.load()

        XCTAssertEqual(harness.model.agentContext, AgentContextSnapshot(screen: "home"))
        await harness.model.agent.launch(mode: .text)
        XCTAssertEqual(harness.agentTransports.created.first?.startedDynamicVariables, ["remux_screen": "home"])
    }

    func testAgentSurvivesSwitchingSessions() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let harness = makeRootModelHarness(servers: [server], workspaces: [base, logs])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.connect(to: logs.id)
        XCTAssertEqual(harness.model.agentContext.session, "logs")
        await harness.model.agent.launch(mode: .text)
        let transport = try XCTUnwrap(harness.agentTransports.created.first)

        harness.model.showActiveSession(base.id)

        XCTAssertEqual(harness.model.agentContext, AgentContextSnapshot(
            screen: "terminal",
            server: "Build Host",
            session: "base"
        ))
        let pushed = await waitUntil { transport.contextUpdates.count == 2 }
        XCTAssertTrue(pushed)
        XCTAssertEqual(transport.contextUpdates, [agentStyle, "User switched to session base on Build Host."])
        XCTAssertEqual(harness.model.agent.phase, .live)
        XCTAssertEqual(harness.agentTransports.created.count, 1)
        XCTAssertEqual(transport.startCount, 1)
        XCTAssertEqual(transport.endCount, 0)

        await harness.model.showLibrary()
        let pushedHome = await waitUntil { transport.contextUpdates.count == 3 }
        XCTAssertTrue(pushedHome)
        XCTAssertEqual(transport.contextUpdates.last, "User went back to the home screen.")
        XCTAssertEqual(harness.model.agent.phase, .live)
    }

    func testAgentContextFollowsTmuxTopologyOfShownSession() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let main = SavedWorkspace(serverID: server.id, sessionName: "main")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [main],
            transportFactory: { _, _, _ in
                DeterministicTmuxControlTransport(chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()])
            }
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()

        await harness.model.connect(to: main.id)

        // The pane shows up before its command and path do, so wait for the whole context.
        let expected = AgentContextSnapshot(
            screen: "terminal",
            server: "Build Host",
            session: "main",
            window: "window-0",
            pane: "%0",
            paneCommand: "zsh",
            panePath: "/home/demo"
        )
        let followed = await waitUntil(timeout: 5) { harness.model.agentContext == expected }
        XCTAssertTrue(followed, "context is \(harness.model.agentContext)")
        XCTAssertEqual(harness.model.agentContext, expected)
    }

    /// Focusing another tmux window, and nothing else, moves the agent's highlights with it.
    func testAgentHighlightsFollowAFocusOnlyWindowChange() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let main = SavedWorkspace(serverID: server.id, sessionName: "main")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [main],
            transportFactory: { _, _, _ in
                DeterministicTmuxControlTransport(chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()])
            }
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: main.id)
        // The pane shows up before its command does, and the topology that brings the command would put the
        // shown window back in front of the one focused below: wait for the whole context.
        let followed = await waitUntil(timeout: 5) { harness.model.agentContext.paneCommand != nil }
        XCTAssertTrue(followed, "context is \(harness.model.agentContext)")

        let active = try XCTUnwrap(harness.model.activeSessions.first)
        let tmux = try XCTUnwrap(harness.model.terminalRuntime(for: active).tmuxModel.session)
        let topology = try XCTUnwrap(tmux.topology)
        let shownWindow = try XCTUnwrap(topology.activeWindowID)
        let first = try XCTUnwrap(topology.windows.first { $0.id == shownWindow })
        let otherID: TmuxWindowID = 9
        func window(_ id: TmuxWindowID, active: Bool) -> TmuxSessionController.WindowInfo {
            TmuxSessionController.WindowInfo(
                id: id, name: "window-\(id.rawValue)", active: active, zoomed: false,
                width: first.width, height: first.height, activePaneID: nil
            )
        }
        func snapshot(activeWindowID: TmuxWindowID) -> TmuxSessionController.TopologySnapshot {
            TmuxSessionController.TopologySnapshot(
                sessionName: topology.sessionName,
                windows: topology.windows.map { window($0.id, active: $0.id == activeWindowID) }
                    + [window(otherID, active: otherID == activeWindowID)],
                panes: topology.panes,
                activeWindowID: activeWindowID
            )
        }
        tmux.handleTopology(snapshot(activeWindowID: shownWindow))

        harness.model.router.activity.begin(
            callID: "a1", tool: "focus_window", verb: "focused",
            target: AgentActionTarget(
                server: "Build Host", session: "main", window: "@\(otherID.rawValue)", pane: nil, paneCommand: nil, panePath: nil
            )
        )
        XCTAssertEqual(harness.model.agentHighlights.highlights, [], "@9 is behind the shown window")

        tmux.handleTopology(snapshot(activeWindowID: otherID))
        let moved = await waitUntil(timeout: 2) { harness.model.agentHighlights.highlights.map(\.id) == ["action:a1"] }
        XCTAssertTrue(moved, "highlights are \(harness.model.agentHighlights.highlights)")
    }

    func testEnablingWidgetEndsVoiceMuxConversation() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey) }
        let harness = makeRootModelHarness(servers: [], workspaces: [])
        await harness.model.load()
        await harness.model.agent.launch(mode: .text)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")

        await harness.model.setUsesSDKWidget(true)

        XCTAssertTrue(harness.model.usesSDKWidget)
        XCTAssertNotEqual(harness.model.agent.phase, .live)
        await harness.model.setUsesSDKWidget(false)
        XCTAssertFalse(harness.model.usesSDKWidget)
    }

    func testEnablingWidgetSetsTheFlagBeforeTheConversationEnds() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey) }
        let harness = makeRootModelHarness(servers: [], workspaces: [])
        await harness.model.load()
        await harness.model.agent.launch(mode: .text)
        let transport = try XCTUnwrap(harness.agentTransports.created.first)
        let gate = AgentTestGate()
        transport.beforeEnd = { await gate.wait() }

        let enabling = Task { await harness.model.setUsesSDKWidget(true) }
        let reached = await gate.reached()
        XCTAssertTrue(reached)
        // The old conversation is still ending; the flag and its stored default are already on.
        XCTAssertTrue(harness.model.usesSDKWidget)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey))
        gate.open()
        await enabling.value
        await harness.model.setUsesSDKWidget(false)
    }

    func testNoVoiceMuxConversationStartsWhileWidgetIsOn() async throws {
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: VoiceMuxRootModel.useSDKWidgetDefaultsKey) }
        let harness = makeRootModelHarness(servers: [], workspaces: [])
        await harness.model.load()
        await harness.model.setUsesSDKWidget(true)

        await harness.model.agent.launch(mode: .text)
        await harness.model.agent.launch(mode: .voice)

        XCTAssertTrue(harness.agentTransports.created.isEmpty)
        if case .failed = harness.model.agent.phase {} else {
            XCTFail("Expected a failed launch, got \(harness.model.agent.phase)")
        }
        await harness.model.setUsesSDKWidget(false)
        await harness.model.agent.launch(mode: .text)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")
    }

    func testAgentContextIsNotPushedAfterConversationEnds() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(servers: [server], workspaces: [base])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.agent.launch(mode: .text)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")
        let transport = try XCTUnwrap(harness.agentTransports.created.first)
        await harness.model.agent.end()

        await harness.model.connect(to: base.id)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(harness.model.agentContext.session, "base")
        XCTAssertEqual(transport.contextUpdates, [agentStyle])
    }

    func testAgentContextQueuedForEndedConversationIsNotToldToTheNext() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let harness = makeRootModelHarness(servers: [server], workspaces: [base, logs])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.connect(to: logs.id)
        await harness.model.agent.launch(mode: .text)
        let first = try XCTUnwrap(harness.agentTransports.created.first)
        let gate = AgentTestGate()
        first.beforeUpdateContext = { await gate.wait() }

        // The first update holds the first conversation's transport; the second queues behind it.
        harness.model.showActiveSession(base.id)
        let held = await gate.reached()
        XCTAssertTrue(held)
        harness.model.showActiveSession(logs.id)
        await harness.model.agent.end()
        await harness.model.agent.launch(mode: .text)
        let wentLive = await agentWaitUntil { harness.model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(harness.model.agent.phase)")
        let second = try XCTUnwrap(harness.agentTransports.created.last)
        XCTAssertFalse(first === second)

        gate.open()
        try? await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(first.contextUpdates, [agentStyle, "User switched to session base on Build Host."])
        XCTAssertEqual(second.contextUpdates, [agentStyle])
    }

    func testAgentContextChangedWhileConnectingIsToldOnceLive() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [base],
            agentScript: .fixture("tool-while-connecting")
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        // The script calls a tool while connecting; the user opens a session meanwhile.
        harness.model.agent.toolHandler = { _ in
            await harness.model.connect(to: base.id)
            return .result("ok")
        }

        await harness.model.agent.launch(mode: .text)

        let transport = try XCTUnwrap(harness.agentTransports.created.first)
        XCTAssertEqual(transport.startedDynamicVariables, ["remux_screen": "home"])
        let told = await waitUntil { transport.contextUpdates.count == 2 }
        XCTAssertTrue(told)
        XCTAssertEqual(transport.contextUpdates, [agentStyle, "User switched to session base on Build Host."])
    }

    func testAgentContextUpdatesArriveInOrder() async throws {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let base = SavedWorkspace(serverID: server.id, sessionName: "base")
        let logs = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let harness = makeRootModelHarness(servers: [server], workspaces: [base, logs])
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: base.id)
        await harness.model.connect(to: logs.id)
        await harness.model.agent.launch(mode: .text)
        let transport = try XCTUnwrap(harness.agentTransports.created.first)

        harness.model.showActiveSession(base.id)
        harness.model.showActiveSession(logs.id)
        harness.model.showActiveSession(base.id)

        let told = await waitUntil { transport.contextUpdates.count == 4 }
        XCTAssertTrue(told, "updates: \(transport.contextUpdates)")
        XCTAssertEqual(transport.contextUpdates, [agentStyle,
            "User switched to session base on Build Host.",
            "User switched to session logs on Build Host.",
            "User switched to session base on Build Host.",
        ])
    }

    private func running(_ names: [String]) -> [DiscoveredSession] {
        names.map { DiscoveredSession(name: $0, isRunning: true) }
    }

    /// What tmux's discovery finds in these tests: tmux at `tmuxPath`, with these sessions.
    private func tmuxListing(_ names: [String]) -> SessionListing {
        SessionListing(executablePath: Self.tmuxPath, sessions: running(names))
    }

    /// Where the harness's discovery finds tmux.
    nonisolated static let tmuxPath = "/usr/bin/tmux"

    /// `TmuxScreenModel` starts connecting in `init`.
    private func waitForConnecting(
        _ model: TmuxScreenModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let didConnect = await waitUntil(timeout: 5) {
            switch model.session?.state {
            case .attaching, .syncing, .ready: return true
            default: return false
            }
        }
        XCTAssertTrue(didConnect, file: file, line: line)
    }

    /// stop() is async (surface -> link -> controller teardown); the
    /// session is nilled when it completes.
    private func waitForStopped(
        _ model: TmuxScreenModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let didStop = await waitUntil(timeout: 5) {
            model.session == nil
        }
        XCTAssertTrue(didStop, file: file, line: line)
    }

    private func descendants<View: UIView>(
        of view: UIView,
        matching _: View.Type
    ) -> [View] {
        var matches: [View] = []
        if let match = view as? View {
            matches.append(match)
        }
        for subview in view.subviews {
            matches.append(contentsOf: descendants(
                of: subview,
                matching: View.self
            ))
        }
        return matches
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func saveTrustedHostIdentity(_ identity: TrustedHostIdentity, root: URL) throws {
        try saveTrustedHostIdentities([identity], root: root)
    }

    private func saveTrustedHostIdentities(
        _ identities: [TrustedHostIdentity],
        root: URL
    ) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(identities)
        try data.write(to: root.appendingPathComponent("trusted-hosts.json"), options: .atomic)
    }

    private func loadTrustedHostIdentities(root: URL) throws -> [TrustedHostIdentity] {
        let data = try Data(contentsOf: root.appendingPathComponent("trusted-hosts.json"))
        return try JSONDecoder().decode([TrustedHostIdentity].self, from: data)
    }

    private func makePublicKeyInstallDraft() -> TmuxConnectionDraft {
        let generatedKey = SSHPrivateKeyInspector.generateEd25519()
        var draft = TmuxConnectionDraft(
            serverID: UUID(uuidString: "1B42C2B6-BE4B-4FA6-A637-641071273214")!
        )
        draft.host = "server.example.test"
        draft.port = "22"
        draft.username = "voicemux"
        draft.privateKeyPEM = generatedKey.privateKeyPEM
        return draft
    }

    private func assertPublicKeyInstallTargetError(
        _ expected: SSHPublicKeyInstallDraftError,
        model: VoiceMuxRootModel,
        mutation: (inout TmuxConnectionDraft) -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var draft = makePublicKeyInstallDraft()
        mutation(&draft)

        XCTAssertThrowsError(try model.publicKeyInstallTarget(for: draft), file: file, line: line) {
            XCTAssertEqual($0 as? SSHPublicKeyInstallDraftError, expected, file: file, line: line)
        }
    }

    private func setupDraft(from model: VoiceMuxRootModel) throws -> TmuxConnectionDraft {
        guard let setup = model.connectionSetup else {
            throw RootModelSetupTestError.expectedSetup
        }
        return setup.draft
    }

    private func makeHostKeyChallenge(
        serverID: SavedServer.ID,
        host: String
    ) -> SSHHostKeyTrustChallenge {
        SSHHostKeyTrustChallenge(
            kind: .unknown,
            serverID: serverID,
            host: host,
            trustedKeyType: nil,
            trustedOpenSSHPublicKey: nil,
            receivedKeyType: "ssh-ed25519",
            receivedOpenSSHPublicKey: "ssh-ed25519 c2V0dXAtaG9zdC1rZXk="
        )
    }

    private func makeChangedHostKeyChallenge(
        serverID: SavedServer.ID,
        host: String,
        trustedIdentity: TrustedHostIdentity,
        receivedOpenSSHPublicKey: String
    ) -> SSHHostKeyTrustChallenge {
        SSHHostKeyTrustChallenge(
            kind: .changed,
            serverID: serverID,
            host: host,
            trustedKeyType: trustedIdentity.keyType,
            trustedOpenSSHPublicKey: trustedIdentity.openSSHPublicKey,
            receivedKeyType: "ssh-ed25519",
            receivedOpenSSHPublicKey: receivedOpenSSHPublicKey
        )
    }

    // MARK: - Haptics

    /// The Haptics switches apply as loaded at launch and as soon as they change.
    func testHapticsFollowTheSettings() async throws {
        addTeardownBlock { @MainActor in Haptic.follow(.default) }
        var saved = TerminalSettings.default
        saved.vibratesForBellsAndAgents = false
        saved.overriddenKeys = [.hapticsBells]
        let harness = makeRootModelHarness(settings: saved)
        await harness.model.load()
        XCTAssertFalse(Haptic.rules.allows(.bellsAndAgents))
        XCTAssertTrue(Haptic.rules.allows(.keysAndButtons))

        await harness.model.updateTerminalSettings { settings in
            settings.vibratesForBellsAndAgents = true
            settings.vibratesForKeysAndButtons = false
        }
        XCTAssertTrue(Haptic.rules.allows(.bellsAndAgents))
        XCTAssertFalse(Haptic.rules.allows(.keysAndButtons))
    }

    private func eventually(
        timeout: Duration = .seconds(2),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    /// Whether `publisher` publishes a value meeting `condition` (its current one included), within a cap that
    /// only keeps a broken run from hanging.
    /// Whether what `read` reads meets `condition`, now or after one of its changes, within `cap`.
    private func firstObserved<Value>(
        _ read: @escaping @MainActor () -> Value,
        cap: TimeInterval = 30,
        where condition: @escaping (Value) -> Bool
    ) async -> Bool {
        let met = XCTestExpectation(description: "observed")
        if condition(read()) { return true }
        let changes = ObservedChanges(read) { value in
            if condition(value) { met.fulfill() }
        }
        defer { changes.cancel() }
        return await XCTWaiter().fulfillment(of: [met], timeout: cap) == .completed
    }

    private func waitUntil(
        timeout: TimeInterval = 1.0,
        condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func makePasswordBackedServer(
        displayName: String = "Build Host",
        host: String = "build.example.test",
        username: String = "builder"
    ) -> (
        server: SavedServer,
        identity: SSHIdentity
    ) {
        let identity = SSHIdentity(
            name: displayName,
            authenticationKind: .password
        )
        let server = SavedServer(
            displayName: displayName,
            host: host,
            username: username,
            identityID: identity.id
        )

        return (server, identity)
    }
}


/// A root model over the root-model tests' dependencies, for tests in other files.
@MainActor
struct RootModelFixture {
    let model: VoiceMuxRootModel
    let savePassword: @MainActor (String, SavedServer.ID) async throws -> Void
    /// Forgets the server's saved password, as a keychain can.
    let deletePassword: @MainActor (SavedServer.ID) async throws -> Void
}

@MainActor
extension XCTestCase {
    /// A root model over the root-model tests' dependencies with `servers` and `workspaces` saved.
    /// `tmuxTransport` makes the transport of each tmux session it opens, given the session's name. Discovery
    /// finds `tmuxSessions` on every server; each tmux discovery runs `onTmuxDiscovery` first.
    func makeRootModelFixture(
        servers: [SavedServer],
        workspaces: [SavedWorkspace] = [],
        tmuxTransport: @escaping @Sendable (String) -> any TmuxControlTransport = { _ in DeterministicTmuxControlTransport(chunks: []) },
        tmuxSessions: [String] = [],
        onTmuxDiscovery: @escaping @Sendable () async -> Void = {}
    ) -> RootModelFixture {
        let harness = makeRootModelHarness(
            servers: servers,
            workspaces: workspaces,
            transportFactory: { target, _, _ in tmuxTransport(target.workspace.sessionName) },
            tmuxSessionDiscoverer: { _, _, _ in
                await onTmuxDiscovery()
                return tmuxSessions
            }
        )
        let credentials = harness.credentialHelper
        return RootModelFixture(
            model: harness.model,
            savePassword: { password, serverID in try await credentials.savePassword(password, for: serverID) },
            deletePassword: { serverID in try await credentials.deletePassword(for: serverID) }
        )
    }
}



private enum RootModelSetupTestError: Error {
    case expectedSetup
}

private actor RecordingSSHAccessVerifier {
    private var results: [Result<Void, Error>]
    private var recordedTargets: [SessionTarget] = []

    init(results: [Result<Void, Error>]) {
        self.results = results
    }

    func verify(_ target: SessionTarget) throws {
        recordedTargets.append(target)
        try results.removeFirst().get()
    }

    func appendResults(_ newResults: [Result<Void, Error>]) {
        results.append(contentsOf: newResults)
    }

    func targets() -> [SessionTarget] {
        recordedTargets
    }
}

private actor RecordingTmuxSessionDiscoverer {
    private var results: [Result<[String], Error>]
    private var recordedTargets: [SessionTarget] = []

    init(results: [Result<[String], Error>]) {
        self.results = results
    }

    func discover(_ target: SessionTarget) throws -> [String] {
        recordedTargets.append(target)
        return try results.removeFirst().get()
    }

    func appendResults(_ newResults: [Result<[String], Error>]) {
        results.append(contentsOf: newResults)
    }

    func targets() -> [SessionTarget] {
        recordedTargets
    }
}

private actor SuspendingTmuxSessionDiscoverer {
    private var continuations: [CheckedContinuation<[String], Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func discover(_ target: SessionTarget) async -> [String] {
        _ = target
        let waiters = waiters
        self.waiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        return await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func waitForCall() async {
        guard continuations.isEmpty else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func resumeAll(with names: [String]) {
        let continuations = continuations
        self.continuations.removeAll()
        for continuation in continuations {
            continuation.resume(returning: names)
        }
    }
}

/// Holds the first discovery until released; later ones answer at once.
private actor FirstSuspendingTmuxSessionDiscoverer {
    private let laterNames: [String]
    private var calls = 0
    private var firstCall: CheckedContinuation<[String], Never>?
    private var firstCallWaiter: CheckedContinuation<Void, Never>?

    init(laterNames: [String]) {
        self.laterNames = laterNames
    }

    func discover(_ target: SessionTarget) async -> [String] {
        _ = target
        calls += 1
        guard calls == 1 else { return laterNames }
        firstCallWaiter?.resume()
        firstCallWaiter = nil
        return await withCheckedContinuation { continuation in
            firstCall = continuation
        }
    }

    func waitForFirstCall() async {
        guard calls == 0 else { return }
        await withCheckedContinuation { continuation in
            firstCallWaiter = continuation
        }
    }

    func resumeFirst(with names: [String]) {
        firstCall?.resume(returning: names)
        firstCall = nil
    }
}

actor RootModelPublicKeyInstallerRecorder {
    private var results: [Result<VoiceMuxSSHExecResult, Error>]
    private var targets: [SSHPublicKeyInstallTarget] = []
    private var credentials: [SSHCredential] = []

    init(results: [Result<VoiceMuxSSHExecResult, Error>]) {
        self.results = results
    }

    func run(
        target: SSHPublicKeyInstallTarget,
        credential: SSHCredential,
        command: String,
        stdin: Data?
    ) throws -> VoiceMuxSSHExecResult {
        _ = command
        _ = stdin
        targets.append(target)
        credentials.append(credential)
        return try results.removeFirst().get()
    }

    func recordedTargets() -> [SSHPublicKeyInstallTarget] {
        targets
    }

    func recordedCredentials() -> [SSHCredential] {
        credentials
    }
}


private extension TerminalRuntime {
    /// These tests' sessions are tmux sessions.
    var tmuxModel: TmuxScreenModel {
        guard case .tmux(let model) = self else { preconditionFailure("expected a tmux runtime") }
        return model
    }
}

@MainActor
private final class RecordingTerminalScreenModelFactory: @unchecked Sendable {
    private(set) var createdKeys: [TerminalRuntimeAttemptKey] = []
    private(set) var createdModels: [TerminalRuntimeAttemptKey: TmuxScreenModel] = [:]
    private(set) var createdTargets: [SessionTarget] = []
    private(set) var recordedUpdates: [TerminalRuntimeStateUpdate] = []
    /// The controller each created model was told to take kitty images from, in creation order.
    private(set) var kittyImageSources: [TmuxSessionController?] = []

    var factory: VoiceMuxRootModel.TerminalScreenModelFactory {
        { target, sessionInstanceID, transportFactory, onRuntimeStateChange, initialClientSize, kittyImageSource in
            self.kittyImageSources.append(kittyImageSource)
            return self.makeModel(
                target: target,
                sessionInstanceID: sessionInstanceID,
                transportFactory: transportFactory,
                onRuntimeStateChange: onRuntimeStateChange,
                initialClientSize: initialClientSize,
                kittyImageSource: kittyImageSource
            )
        }
    }

    func clearRecordedUpdates() {
        recordedUpdates.removeAll()
    }

    func makeModel(
        target: SessionTarget,
        sessionInstanceID: UUID,
        transportFactory: @escaping TmuxScreenModel.TransportFactory,
        onRuntimeStateChange: @escaping (TerminalRuntimeStateUpdate) -> Void,
        initialClientSize: TmuxSessionController.ClientSize?,
        kittyImageSource: TmuxSessionController? = nil
    ) -> TmuxScreenModel {
        let key = TerminalRuntimeAttemptKey(
            workspaceID: target.workspace.id,
            instanceID: sessionInstanceID
        )
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: sessionInstanceID,
            transportFactory: transportFactory,
            onRuntimeStateChange: { update in
                self.recordedUpdates.append(update)
                onRuntimeStateChange(update)
            },
            initialClientSize: initialClientSize ?? .rootModelTestViewport,
            kittyImageSource: kittyImageSource
        )
        createdKeys.append(key)
        createdModels[key] = model
        createdTargets.append(target)
        return model
    }
}


private final class RecordingAttachmentTransferServiceFactory: @unchecked Sendable {
    private(set) var targets: [SessionTarget] = []

    var factory: @Sendable (SessionTarget, TrustedHostStore, VoiceMuxSSHRootService) -> any GhosttyAttachmentTransferService {
        { target, _, _ in
            self.targets.append(target)
            return FailingGhosttyAttachmentTransferService()
        }
    }
}


private enum RecordingRootTransportEvent: Equatable {
    case created(UUID)
    case prepared(UUID)
    case closed(UUID)
}

private final class SuspendingSSHConnectionPrewarmer: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedTargets: [SessionTarget] = []
    private var suspended: [(target: SessionTarget, continuation: CheckedContinuation<Void, Never>)] = []

    var targets: [SessionTarget] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTargets
    }

    func recordAndSuspend(_ target: SessionTarget) async {
        await withCheckedContinuation { continuation in
            lock.lock()
            recordedTargets.append(target)
            suspended.append((target, continuation))
            lock.unlock()
        }
    }

    func resumeAll() {
        resume { _ in true }
    }

    /// Resumes the suspended prewarms whose target matches.
    func resume(where matches: (SessionTarget) -> Bool) {
        lock.lock()
        let resumed = suspended.filter { matches($0.target) }
        suspended.removeAll { matches($0.target) }
        lock.unlock()

        for entry in resumed {
            entry.continuation.resume()
        }
    }
}

private final class RecordingSSHConnectionPrewarmer: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedTargets: [SessionTarget] = []

    var targets: [SessionTarget] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTargets
    }

    func record(_ target: SessionTarget) {
        lock.lock()
        recordedTargets.append(target)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        recordedTargets.removeAll()
        lock.unlock()
    }
}

private final class RecordingRootTransportFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedEvents: [RecordingRootTransportEvent] = []
    private var recordedTargets: [SessionTarget] = []

    var events: [RecordingRootTransportEvent] {
        lock.lock()
        defer { lock.unlock() }
        return recordedEvents
    }

    var createdIDs: [UUID] {
        events.compactMap { event in
            if case .created(let id) = event { return id }
            return nil
        }
    }

    /// Transports prepared at least once. The link re-prepares its
    /// claimed transport (contractually idempotent), so raw prepared
    /// EVENT counts over-count; identity is what the pool tests mean.
    var preparedIDs: Set<UUID> {
        Set(events.compactMap { event in
            if case .prepared(let id) = event { return id }
            return nil
        })
    }

    var targets: [SessionTarget] {
        lock.lock()
        defer { lock.unlock() }
        return recordedTargets
    }

    func makeTransport(
        target: SessionTarget,
        trustedHostStore: TrustedHostStore
    ) -> any TmuxControlTransport {
        _ = trustedHostStore
        let transport = RecordingRootTmuxControlTransport(factory: self)
        record(target: target)
        record(.created(transport.id))
        return transport
    }

    func record(target: SessionTarget) {
        lock.lock()
        recordedTargets.append(target)
        lock.unlock()
    }

    func record(_ event: RecordingRootTransportEvent) {
        lock.lock()
        recordedEvents.append(event)
        lock.unlock()
    }

    func reset() {
        lock.lock()
        recordedEvents.removeAll()
        recordedTargets.removeAll()
        lock.unlock()
    }
}

private actor RecordingRootTmuxControlTransport: TmuxControlTransport {
    nonisolated let id = UUID()
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let factory: RecordingRootTransportFactory

    init(factory: RecordingRootTransportFactory) {
        self.factory = factory

        var capturedContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
    }

    func prepare() async {
        factory.record(.prepared(id))
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        _ = initialViewport
    }

    func send(_ data: Data) async throws {
        if TmuxControlClientExit.isRequested(in: data) {
            continuation.finish()
        }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        _ = disposition
        factory.record(.closed(id))
        continuation.finish()
    }
}



private actor FailingSaveTerminalSettingsRepository: TerminalSettingsRepository {
    enum Failure: Error {
        case saveFailed
    }

    private var settings = TerminalSettings.default

    func loadSettings() async throws -> TerminalSettings {
        settings
    }

    func saveSettings(_ settings: TerminalSettings) async throws {
        _ = settings
        throw Failure.saveFailed
    }
}



/// A network path the test controls: usable or not, and a usable change on demand.
final class TestNetworkPath: VoiceMuxNetworkPathObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var usable: Bool
    private var onUsablePathChange: (@Sendable () -> Void)?

    init(isUsable: Bool = true) {
        usable = isUsable
    }

    var isUsable: Bool {
        lock.withLock { usable }
    }

    func attach(_ onUsablePathChange: @escaping @Sendable () -> Void) {
        lock.withLock { self.onUsablePathChange = onUsablePathChange }
    }

    func becomeUsable() {
        let onUsablePathChange = lock.withLock { () -> (@Sendable () -> Void)? in
            usable = true
            return self.onUsablePathChange
        }
        onUsablePathChange?()
    }
}

/// Each session's control client tells the tmux server which VoiceMux build attached, and takes its own entry away
/// when the session is closed.
@MainActor
extension VoiceMuxRootModelTests {
    func testEachAttachedClientAnnouncesItsBuildAndAClosedOneTakesItsEntryAway() async throws {
        let passwordBackedServer = makePasswordBackedServer()
        let server = passwordBackedServer.server
        let first = SavedWorkspace(serverID: server.id, sessionName: "base")
        let second = SavedWorkspace(serverID: server.id, sessionName: "logs")
        let store = SimulatedTmuxServerStore()
        let clients = ClientNames()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [first, second],
            identities: [passwordBackedServer.identity],
            transportFactory: { target, _, _ in
                var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
                tmux.sessionName = target.workspace.sessionName
                tmux.clientName = clients.next()
                tmux.store = store
                return SimulatedTmuxControlTransport(server: tmux)
            }
        )
        try await harness.credentialStore.saveCredential(
            .password("demo-password"),
            identityID: passwordBackedServer.identity.id
        )
        await harness.model.load()

        await harness.model.connect(to: first.id)
        let announced = await waitUntil(timeout: 10) { store.allServerOptions.count == 1 }
        XCTAssertTrue(announced, "the first client never announced its build")
        await harness.model.connect(to: second.id)
        let both = await waitUntil(timeout: 10) { store.allServerOptions.count == 2 }
        XCTAssertTrue(both, "the second client never announced its build")

        let build = TmuxClientAnnouncer.Build.current
        XCTAssertEqual(store.environment("VOICEMUX_APP_VERSION"), build.versionAndBuild)
        // A transport may be made ahead of the attach, so which tty each client got isn't fixed.
        XCTAssertTrue(store.allServerOptions.keys.allSatisfy { $0.hasPrefix("@voicemux-client-dev-pts-") })
        let firstKey = Set(store.allServerOptions.keys)
        for value in store.allServerOptions.values {
            XCTAssertTrue(value.hasPrefix("\(build.versionAndBuild) \(build.deviceModel) iOS \(build.systemVersion) "), value)
        }

        harness.model.disconnectActiveSession(second.id)
        let left = await waitUntil(timeout: 10) { store.allServerOptions.count == 1 }
        XCTAssertTrue(left, "the closed session's entry stayed")
        XCTAssertTrue(firstKey.isSuperset(of: store.allServerOptions.keys))
    }
}

/// Names each simulated control client as tmux names a tty: `/dev/pts/1`, `/dev/pts/2`, ...
private final class ClientNames: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> String {
        lock.withLock {
            count += 1
            return "/dev/pts/\(count)"
        }
    }
}

/// A session the app creates: the launch script prints no server identity, as the session doesn't exist yet when it
/// runs, so the session asks tmux once it is attached, and its composer drafts are kept as an attached session's are.
@MainActor
extension VoiceMuxRootModelTests {
    func testASessionWhoseLaunchNamedNoServerAsksTmuxForIt() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let notes = SavedWorkspace(serverID: server.id, sessionName: "notes")
        let store = SimulatedTmuxServerStore()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [notes],
            transportFactory: { target, _, _ in
                Self.simulatedTmux(target.workspace.sessionName, store: store, printsIdentity: false)
            }
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: notes.id)

        let active = try XCTUnwrap(harness.model.activeSessions.first)
        let tmux = try XCTUnwrap(harness.model.terminalRuntime(for: active).tmuxModel.session)
        let named = await waitUntil(timeout: 10) { tmux.serverIdentity == SimulatedTmuxServer.identity }
        XCTAssertTrue(named, "the session never learned its server: \(String(describing: tmux.serverIdentity))")
        XCTAssertEqual(store.identityQueryCount, 1)
    }

    func testASessionThatTmuxCannotNameIsAskedOnlyOnce() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let notes = SavedWorkspace(serverID: server.id, sessionName: "notes")
        let store = SimulatedTmuxServerStore()
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [notes],
            transportFactory: { target, _, _ in
                Self.simulatedTmux(target.workspace.sessionName, store: store, printsIdentity: false, answers: false)
            }
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: notes.id)

        let active = try XCTUnwrap(harness.model.activeSessions.first)
        let tmux = try XCTUnwrap(harness.model.terminalRuntime(for: active).tmuxModel.session)
        let asked = await waitUntil(timeout: 10) { store.identityQueryCount > 0 }
        XCTAssertTrue(asked, "the session never asked tmux which server it is on")
        // Past several of the controller's round trips: an empty answer isn't asked again.
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(tmux.serverIdentity)
        XCTAssertEqual(store.identityQueryCount, 1)
    }

    /// A draft written in a session whose launch named no server comes back when the session is opened again,
    /// whose launch names it.
    func testADraftInASessionWhoseLaunchNamedNoServerComesBackOnRelaunch() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let notes = SavedWorkspace(serverID: server.id, sessionName: "notes")
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RootModelComposerDrafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let drafts = ComposerDraftStore(directory: directory)
        func harness(printsIdentity: Bool) -> VoiceMuxRootModelHarness {
            makeRootModelHarness(
                servers: [server],
                workspaces: [notes],
                transportFactory: { target, _, _ in
                    Self.simulatedTmux(target.workspace.sessionName, printsIdentity: printsIdentity)
                },
                composerDraftStore: drafts
            )
        }

        let first = harness(printsIdentity: false)
        try await first.credentialHelper.savePassword("demo-password", for: server.id)
        await first.model.load()
        await first.model.connect(to: notes.id)
        let persistence = try XCTUnwrap(first.model.composerDrafts)
        let followed = await waitUntil(timeout: 10) { persistence.currentKey != nil }
        XCTAssertTrue(followed, "the composer has no key to keep the draft under")
        first.model.composer.draft = "typed in a session the app made"
        persistence.flush()

        let second = harness(printsIdentity: true)
        try await second.credentialHelper.savePassword("demo-password", for: server.id)
        await second.model.load()
        await second.model.connect(to: notes.id)
        let restored = await waitUntil(timeout: 10) { second.model.composer.draft == "typed in a session the app made" }
        XCTAssertTrue(restored, "the draft didn't come back: \(second.model.composer.draft)")
    }

    private nonisolated static func simulatedTmux(
        _ sessionName: String, store: SimulatedTmuxServerStore = SimulatedTmuxServerStore(),
        printsIdentity: Bool, answers: Bool = true
    ) -> SimulatedTmuxControlTransport {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        tmux.sessionName = sessionName
        tmux.store = store
        tmux.printsIdentityAtStartup = printsIdentity
        tmux.answersIdentityQuery = answers
        return SimulatedTmuxControlTransport(server: tmux)
    }
}

/// Follows what `read` reads through Observation, telling `changed` each new value on the main turn after it lands,
/// until cancelled. The model's tests watched its `@Published` publishers this way before it became `@Observable`.
@MainActor
final class ObservedChanges<Value> {
    private let read: @MainActor () -> Value
    private let changed: @MainActor (Value) -> Void
    private var isCancelled = false

    init(_ read: @escaping @MainActor () -> Value, changed: @escaping @MainActor (Value) -> Void) {
        self.read = read
        self.changed = changed
        arm()
    }

    func cancel() { isCancelled = true }

    private func arm() {
        guard !isCancelled else { return }
        withObservationTracking { _ = read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isCancelled else { return }
                self.arm()
                self.changed(self.read())
            }
        }
    }
}

/// What `capture` saw at each change to what `read` reads, paired with the value that change set: `capture` runs
/// as the change is made, before anything that follows it, as a `@Published` sink did.
@MainActor
final class ChangeSnapshots<Value, Snapshot> {
    private let read: @MainActor () -> Value
    private let capture: @MainActor () -> Snapshot
    private var before: [(value: Value, snapshot: Snapshot)] = []
    private var isCancelled = false

    init(_ read: @escaping @MainActor () -> Value, capture: @escaping @MainActor () -> Snapshot) {
        self.read = read
        self.capture = capture
        arm()
    }

    /// Each change's value and what `capture` saw as it was made, in order.
    var changes: [(value: Value, snapshot: Snapshot)] {
        // Each entry holds the value before its change; the change's own value is the next entry's, or the current.
        let values = before.dropFirst().map(\.value) + [read()]
        return zip(values, before.map(\.snapshot)).map { (value: $0, snapshot: $1) }
    }

    func cancel() { isCancelled = true }

    private func arm() {
        guard !isCancelled else { return }
        // Runs as the change is made, outside the registrar's lock, so it can watch for the next change at once.
        withObservationTracking { _ = read() } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isCancelled else { return }
                self.before.append((value: self.read(), snapshot: self.capture()))
                self.arm()
            }
        }
    }
}
