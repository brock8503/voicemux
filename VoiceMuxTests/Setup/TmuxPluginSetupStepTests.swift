import SwiftUI
@testable import VoiceMux
import XCTest

@MainActor
final class TmuxPluginSetupStepTests: XCTestCase {
    /// A remote with set answers, which counts its calls.
    @MainActor private final class StubRemote: TmuxPluginRemote {
        var probe: TmuxPluginProbe
        var installErrors: [Error] = []
        var detectErrors: [Error] = []
        /// Holds an install until the test opens it.
        var installGate: CheckedContinuation<Void, Never>?
        var holdsInstall = false
        var detects = 0
        var installs: [TmuxPluginChange] = []

        init(_ probe: TmuxPluginProbe) { self.probe = probe }

        func detect(serverID: SavedServer.ID) async throws -> TmuxPluginProbe {
            detects += 1
            if !detectErrors.isEmpty { throw detectErrors.removeFirst() }
            return probe
        }

        func install(_ change: TmuxPluginChange, serverID: SavedServer.ID) async throws -> TmuxPluginInstallResult {
            installs.append(change)
            if holdsInstall { await withCheckedContinuation { installGate = $0 } }
            if !installErrors.isEmpty { throw installErrors.removeFirst() }
            return TmuxPluginInstallResult(isLoaded: true, backupPath: "~/.tmux.conf.voicemux-backup-1")
        }
    }

    /// What the page's buttons asked of the shell.
    @MainActor private final class Recorder {
        var calls: [String] = []
        var actions: SetupPageActions {
            SetupPageActions(
                next: { self.calls.append("next") },
                finishStep: { self.calls.append("finish") },
                skipStep: { self.calls.append("skip") }
            )
        }
    }

    private static func probe(tpm: Bool = true, loaded: Bool = false) -> TmuxPluginProbe {
        let text = "run '~/.tmux/plugins/tpm/tpm'\n"
        let report = """
        config=~/.tmux.conf
        configLocation=home
        configSum=1 \(text.utf8.count)
        configBytes=\(text.utf8.count)
        pluginsDir=~/.tmux/plugins
        tpm=\(tpm ? 1 : 0)
        pluginDir=0
        loaded=\(loaded ? 1 : 0)
        git=1
        tmux=1
        --config--
        \(text)
        """
        return TmuxPluginProbe(report: Data(report.utf8))!
    }

    /// The context the last `makeStep` built the step with.
    private var lastContext: SetupContext?

    /// A step on a library of one server, Alpha (none with `noServer`).
    private func makeStep(
        noServer: Bool = false, withBravo: Bool = false, usesTmuxConfig: Bool = true, cached: [String: String]? = nil,
        remote: StubRemote
    ) async throws -> (TmuxPluginSetupStep, VoiceMuxRootModel, [SavedServer]) {
        let identity = SSHIdentity(name: "Alpha", authenticationKind: .password)
        let alpha = SavedServer(
            displayName: "Alpha", host: "alpha.example.test", username: "alpha", identityID: identity.id,
            usesTmuxConfig: usesTmuxConfig
        )
        let bravo = SavedServer(displayName: "Bravo", host: "bravo.example.test", username: "bravo", identityID: identity.id)
        // Alpha last, so it is the default (the newest).
        let servers = noServer ? [] : (withBravo ? [bravo, alpha] : [alpha])
        let cache = InMemoryTmuxConfigCacheStore()
        if let cached, !noServer {
            await cache.save(TmuxConfigCacheEntry(options: cached, readAt: Date()), serverID: alpha.id)
        }
        let harness = makeRootModelHarness(servers: servers, identities: [identity], tmuxConfigCache: cache)
        await harness.model.load()
        let shortcuts = ShortcutStore(repository: FileBackedShortcutRepository(
            rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        ))
        let context = SetupContext(model: harness.model, shortcutStore: shortcuts, environment: [:])
        lastContext = context
        return (TmuxPluginSetupStep(context: context, remote: remote), harness.model, servers)
    }

    func testIdentity() async throws {
        let (step, _, _) = try await makeStep(remote: StubRemote(Self.probe()))
        XCTAssertEqual(step.id, .tmuxPlugin)
        XCTAssertEqual(step.title, "tmux plugin")
        XCTAssertEqual(step.settingsRowTitle, "Install the plugin…")
        XCTAssertEqual(step.doneSummary(), "tmux plugin")
        XCTAssertTrue(step.canSkip)
    }

    func testNoServerOffersSkipForNow() async throws {
        let (step, _, _) = try await makeStep(noServer: true, remote: StubRemote(Self.probe()))
        XCTAssertEqual(step.phase, .noServer)
        XCTAssertEqual(step.noteText, "Connect a server first. You can install the plugin later from Settings.")
        let recorder = Recorder()
        let page = step.page(at: 0, in: .full, actions: recorder.actions)
        XCTAssertEqual(page.identifier, "setup.page.tmuxPlugin.install")
        XCTAssertEqual(page.primary.title, "Skip for now")
        XCTAssertNil(page.secondary)
        page.primary.action()
        XCTAssertEqual(recorder.calls, ["skip"])
    }

    func testCheckReadyShowsInstallAndConfirmsBeforeInstalling() async throws {
        let remote = StubRemote(Self.probe())
        let (step, _, _) = try await makeStep(remote: remote)
        await step.check()
        guard case .ready(.install(let change)) = step.phase else { return XCTFail("\(step.phase)") }
        XCTAssertEqual(change.addedLines, ["set -g @plugin 'brock8503/tmux-voicemux-plugin'"])

        let recorder = Recorder()
        let page = step.page(at: 0, in: .full, actions: recorder.actions)
        XCTAssertEqual(page.primary.title, "Install plugin")
        XCTAssertEqual(page.secondary?.title, "Not now")
        page.primary.action()
        XCTAssertTrue(step.isConfirming)
        XCTAssertEqual(remote.installs.count, 0, "installed before the confirmation")
        page.secondary?.action()
        XCTAssertEqual(recorder.calls, ["skip"])
    }

    func testInstalledFinishesTheStep() async throws {
        let remote = StubRemote(Self.probe())
        let (step, _, _) = try await makeStep(remote: remote)
        await step.check()
        await step.install()
        XCTAssertEqual(remote.installs.count, 1)
        XCTAssertEqual(step.phase, .installed(TmuxPluginInstallResult(isLoaded: true, backupPath: "~/.tmux.conf.voicemux-backup-1")))
        XCTAssertTrue(step.resultLines.contains("Installed. VoiceMux now reads its settings from tmux on Alpha."))
        XCTAssertTrue(step.resultLines.contains("Your old config is at ~/.tmux.conf.voicemux-backup-1."))

        let recorder = Recorder()
        let page = step.page(at: 0, in: .full, actions: recorder.actions)
        XCTAssertEqual(page.primary.title, "Continue")
        page.primary.action()
        XCTAssertEqual(recorder.calls, ["finish"])
    }

    func testAlreadyInstalledSkipsTheInstall() async throws {
        let remote = StubRemote(Self.probe(loaded: true))
        let (step, _, _) = try await makeStep(remote: remote)
        await step.check()
        XCTAssertEqual(step.phase, .ready(.installed))
        let recorder = Recorder()
        let page = step.page(at: 0, in: .full, actions: recorder.actions)
        XCTAssertEqual(page.primary.title, "Continue")
        XCTAssertNil(page.secondary)
        page.primary.action()
        XCTAssertEqual(recorder.calls, ["finish"])
        XCTAssertEqual(remote.installs.count, 0)
        XCTAssertEqual(step.settingsBadge, "installed")
    }

    func testAChangedConfigAsksToCheckAgain() async throws {
        let remote = StubRemote(Self.probe())
        remote.installErrors = [TmuxPluginRemoteError.configChanged]
        let (step, _, _) = try await makeStep(remote: remote)
        await step.check()
        await step.install()
        XCTAssertEqual(step.phase, .installFailed(.configChanged))
        let page = step.page(at: 0, in: .full, actions: Recorder().actions)
        XCTAssertEqual(page.primary.title, "Check Again")
        XCTAssertEqual(page.secondary?.title, "Not now")
        page.primary.action()
        await step.waitForWork()
        XCTAssertEqual(remote.detects, 2)
        guard case .ready(.install) = step.phase else { return XCTFail("\(step.phase)") }
    }

    func testAFetchFailureSaysTheConfigIsUnchanged() async throws {
        let remote = StubRemote(Self.probe())
        remote.installErrors = [TmuxPluginRemoteError.cloneFailed]
        let (step, _, _) = try await makeStep(remote: remote)
        await step.check()
        await step.install()
        XCTAssertEqual(step.phase, .installFailed(.fetchFailed))
        XCTAssertEqual(
            step.failureText,
            "Couldn’t download the plugin to Alpha. Your config is unchanged. Try again later."
        )
        XCTAssertEqual(step.page(at: 0, in: .full, actions: Recorder().actions).primary.title, "Try Again")
    }

    func testARestoreFailureDoesntSayTheConfigIsUnchanged() async throws {
        let remote = StubRemote(Self.probe())
        remote.installErrors = [TmuxPluginRemoteError.restoreFailed]
        let (step, _, _) = try await makeStep(remote: remote)
        await step.check()
        await step.install()
        XCTAssertEqual(step.phase, .installFailed(.restoreFailed))
        XCTAssertEqual(
            step.failureText,
            "Couldn’t install the plugin on Alpha, and couldn’t put ~/.tmux.conf back. "
                + "Your old config is beside it, in a file whose name ends .voicemux-backup and the time."
        )
    }

    /// Picking another server while an install runs is refused, so the install finishes on its own server and
    /// says so.
    func testTheServerCantChangeWhileInstalling() async throws {
        let remote = StubRemote(Self.probe())
        remote.holdsInstall = true
        let (step, _, servers) = try await makeStep(withBravo: true, remote: remote)
        let alpha = try XCTUnwrap(step.serverID)
        let bravo = try XCTUnwrap(servers.map(\.id).first { $0 != alpha })
        await step.check()
        step.startInstall()
        while remote.installGate == nil { await Task.yield() }
        XCTAssertEqual(step.phase, .installing)
        XCTAssertFalse(step.canChangeServer)

        step.selectServer(bravo)
        XCTAssertEqual(step.serverID, alpha)
        remote.installGate?.resume()
        await step.waitForWork()
        guard case .installed = step.phase else { return XCTFail("\(step.phase)") }
        XCTAssertTrue(step.canChangeServer)
        step.selectServer(bravo)
        XCTAssertEqual(step.serverID, bravo)
        await step.waitForWork()
        XCTAssertEqual(remote.detects, 2)
    }

    /// While the install runs, the wizard can't skip, go back or close under it; a check in flight is dropped
    /// when the run moves on.
    func testTheWizardWaitsForAnInstallAndDropsACheck() async throws {
        let remote = StubRemote(Self.probe())
        remote.holdsInstall = true
        let (step, _, _) = try await makeStep(remote: remote)
        XCTAssertFalse(step.isBusy)
        await step.check()
        step.startInstall()
        while remote.installGate == nil { await Task.yield() }
        XCTAssertTrue(step.isBusy)
        remote.installGate?.resume()
        await step.waitForWork()
        XCTAssertFalse(step.isBusy)

        step.startCheck()
        XCTAssertFalse(step.isBusy, "a check holds the wizard")
        step.stepConcluded(.skipped)
        await step.waitForWork()
        XCTAssertEqual(step.phase, .checking, "a dropped check reported")
    }

    /// A new check forgets what the last one found, so a failed check shows no other server's status or change.
    func testACheckForgetsTheLastServersFindings() async throws {
        let remote = StubRemote(Self.probe())
        let (step, _, servers) = try await makeStep(withBravo: true, remote: remote)
        await step.check()
        XCTAssertNotNil(step.change)
        remote.detectErrors = [TmuxPluginRemoteError.unreadableReport]
        step.selectServer(try XCTUnwrap(servers.map(\.id).first { $0 != step.serverID }))
        await step.waitForWork()
        XCTAssertEqual(step.phase, .checkFailed(.other))
        XCTAssertNil(step.change)
        XCTAssertNil(step.probe)
    }

    func testFailuresMapToTheirKinds() {
        XCTAssertEqual(TmuxPluginFailure(TmuxPluginRemoteError.installFailed), .fetchFailed)
        XCTAssertEqual(TmuxPluginFailure(TmuxPluginRemoteError.configChanged), .configChanged)
        XCTAssertEqual(TmuxPluginFailure(TmuxPluginRemoteError.writeFailed), .other)
        XCTAssertEqual(TmuxPluginFailure(CocoaError(.fileNoSuchFile)), .other)
        XCTAssertEqual(TmuxPluginFailure(TmuxPluginRemoteError.restoreFailed), .restoreFailed)
    }

    func testFocusedHasThreePagesAndFullHasOne() async throws {
        let (step, _, _) = try await makeStep(remote: StubRemote(Self.probe()))
        XCTAssertEqual(step.pageCount(in: .full), 1)
        XCTAssertEqual(step.pageCount(in: .focused), 3)
        await step.check()
        let recorder = Recorder()
        let check = step.page(at: 0, in: .focused, actions: recorder.actions)
        XCTAssertEqual(check.identifier, "setup.page.tmuxPlugin.check")
        XCTAssertEqual(check.primary.title, "Next")
        check.primary.action()
        XCTAssertEqual(recorder.calls, ["next"])
        let change = step.page(at: 1, in: .focused, actions: recorder.actions)
        XCTAssertEqual(change.identifier, "setup.page.tmuxPlugin.change")
        XCTAssertEqual(change.primary.title, "Install plugin")
        await step.install()
        let installed = step.page(at: 1, in: .focused, actions: recorder.actions)
        XCTAssertEqual(installed.primary.title, "Next")
        let result = step.page(at: 2, in: .focused, actions: recorder.actions)
        XCTAssertEqual(result.identifier, "setup.page.tmuxPlugin.result")
        XCTAssertEqual(result.primary.title, "Done")
        result.primary.action()
        XCTAssertEqual(recorder.calls.last, "finish")
    }

    func testBadgeFollowsTheCachedSchema() async throws {
        let (plain, _, _) = try await makeStep(cached: ["@voicemux-theme": "latte"], remote: StubRemote(Self.probe()))
        XCTAssertNil(plain.settingsBadge)
        let (withPlugin, _, _) = try await makeStep(
            cached: ["@voicemux-schema": "1", "@voicemux-theme": "latte"], remote: StubRemote(Self.probe())
        )
        XCTAssertEqual(withPlugin.settingsBadge, "installed")
    }

    func testDefaultServerPrefersTheOneConnectedThenOnScreen() {
        let a = UUID(), b = UUID(), c = UUID()
        func pick(_ connected: UUID?, _ onScreen: UUID?, _ lastShown: UUID?, _ servers: [UUID]) -> UUID? {
            TmuxPluginSetupStep.defaultServerID(connected: connected, onScreen: onScreen, lastShown: lastShown, servers: servers)
        }
        XCTAssertEqual(pick(a, b, c, [a, b, c]), a)
        XCTAssertEqual(pick(nil, b, c, [a, b, c]), b)
        XCTAssertEqual(pick(nil, nil, a, [a, b, c]), a)
        XCTAssertEqual(pick(nil, nil, nil, [a, b, c]), c)
        XCTAssertEqual(pick(UUID(), nil, nil, [a]), a, "a connected server no longer saved")
        XCTAssertNil(pick(nil, nil, nil, []))
    }

    /// The step is made with the run's other steps, before step 1 connects; the page starts on the server step 1
    /// connected once it shows.
    func testThePageStartsOnTheServerStepOneConnected() async throws {
        let remote = StubRemote(Self.probe())
        let (step, _, servers) = try await makeStep(withBravo: true, remote: remote)
        let other = try XCTUnwrap(servers.map(\.id).first { $0 != step.serverID })
        lastContext?.run.serverConnected(other)
        step.checkIfNeeded()
        await step.waitForWork()
        XCTAssertEqual(step.serverID, other)
        guard case .ready = step.phase else { return XCTFail("\(step.phase)") }
        XCTAssertEqual(remote.detects, 1)
    }

    /// A server the user picked stays picked.
    func testAPickedServerStaysPicked() async throws {
        let (step, _, servers) = try await makeStep(withBravo: true, remote: StubRemote(Self.probe()))
        let first = try XCTUnwrap(step.serverID)
        let other = try XCTUnwrap(servers.map(\.id).first { $0 != first })
        step.selectServer(other)
        await step.waitForWork()
        lastContext?.run.serverConnected(first)
        step.checkIfNeeded()
        await step.waitForWork()
        XCTAssertEqual(step.serverID, other)
    }

    func testASuccessfulInstallTurnsOnTmuxConfig() async throws {
        let (step, model, servers) = try await makeStep(usesTmuxConfig: false, remote: StubRemote(Self.probe()))
        await step.check()
        await step.install()
        XCTAssertEqual(model.library.server(id: servers[0].id)?.usesTmuxConfig, true)
        XCTAssertTrue(step.resultLines.contains("Turned on Use tmux config for Alpha."))

        let (onStep, _, _) = try await makeStep(remote: StubRemote(Self.probe()))
        await onStep.check()
        await onStep.install()
        XCTAssertFalse(onStep.resultLines.contains { $0.hasPrefix("Turned on") })
    }
}
