@testable import VoiceMux
import XCTest

@MainActor
final class TmuxPluginRemoteTests: XCTestCase {
    private let serverID = UUID()
    private let detectReport = """
    config=~/.tmux.conf
    configLocation=home
    configSum=1 2
    configBytes=0
    pluginsDir=~/.tmux/plugins
    tpm=1
    pluginDir=0
    loaded=0
    git=1
    tmux=1
    --config--

    """

    private final class Calls {
        var commands: [String] = []
        var stdins: [Data?] = []
        var serverIDs: [SavedServer.ID] = []
    }

    private func remote(
        exitStatus: Int = 0, stdout: String = "", calls: Calls = Calls()
    ) -> LiveTmuxPluginRemote {
        LiveTmuxPluginRemote(script: "echo 'hi'") { serverID, command, stdin in
            calls.serverIDs.append(serverID)
            calls.commands.append(command)
            calls.stdins.append(stdin)
            return VoiceMuxSSHExecResult(exitStatus: exitStatus, stdout: Data(stdout.utf8), stderr: Data())
        }
    }

    private let change = TmuxPluginChange(
        method: .tpm, configPath: "~/.tmux.conf", addedLines: ["x"], contextLine: nil,
        commands: [], newConfigText: "new text\n", configSum: "123 45"
    )

    func testTheBundledScriptIsQuotedForSh() throws {
        let command = try LiveTmuxPluginRemote.command(script: "echo 'hi'", arguments: ["detect"], tmuxProgram: nil)
        let prelude = "PATH=\"${PATH:+$PATH:}\(RemoteProgramCommand.fallbackPath)\"; export PATH\n"
        XCTAssertEqual(command, "exec sh -c '\(prelude)echo '\\''hi'\\''' voicemux-setup 'detect'")
        XCTAssertNoThrow(try LiveTmuxPluginRemote.bundledScript(bundle: .main))
    }

    /// tmux is found where the app finds it: on the extended PATH, or at the server's own path.
    func testTheCommandFindsTmuxLikeTheApp() throws {
        let command = try LiveTmuxPluginRemote.command(script: "x", arguments: [], tmuxProgram: "/opt/my tmux/tmux")
        XCTAssertTrue(command.contains("/opt/homebrew/bin"), command)
        XCTAssertTrue(command.contains("tmux_program='\\''/opt/my tmux/tmux'\\''\n"), command)
    }

    func testDetectPassesTheServersTmuxPath() async throws {
        let calls = Calls()
        let report = detectReport
        let remote = LiveTmuxPluginRemote(script: "x", tmuxProgram: { _ in "/opt/bin/tmux" }) { _, command, _ in
            calls.commands.append(command)
            return VoiceMuxSSHExecResult(exitStatus: 0, stdout: Data(report.utf8), stderr: Data())
        }
        _ = try await remote.detect(serverID: serverID)
        XCTAssertTrue(try XCTUnwrap(calls.commands.first).contains("tmux_program='\\''/opt/bin/tmux'\\''"))
    }

    func testDetectCommandCarriesTheModeAfterTheScript() async throws {
        let calls = Calls()
        let probe = try await remote(stdout: detectReport, calls: calls).detect(serverID: serverID)
        XCTAssertTrue(probe.hasTPM)
        XCTAssertEqual(calls.serverIDs, [serverID])
        XCTAssertTrue(try XCTUnwrap(calls.commands.first).hasSuffix("' voicemux-setup 'detect'"))
        XCTAssertEqual(calls.stdins, [nil])
    }

    func testAnUnreadableReportThrows() async {
        do {
            _ = try await remote(stdout: "nonsense").detect(serverID: serverID)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TmuxPluginRemoteError, .unreadableReport)
        }
    }

    func testInstallSendsTheNewTextAndTheSum() async throws {
        let calls = Calls()
        _ = try await remote(stdout: "loaded=1\nbackup=\n", calls: calls).install(change, serverID: serverID)
        XCTAssertEqual(calls.stdins, [Data("new text\n".utf8)])
        XCTAssertTrue(try XCTUnwrap(calls.commands.first).hasSuffix(
            "' voicemux-setup 'install' '123 45' 'tpm' 'https://github.com/brock8503/tmux-voicemux-plugin'"
        ))
    }

    func testExitCodesMapToErrors() async {
        let expected: [(Int, TmuxPluginRemoteError)] = [
            (3, .configChanged), (4, .cloneFailed), (5, .installFailed), (6, .writeFailed), (7, .restoreFailed),
            (9, .exit(9)),
        ]
        for (status, mapped) in expected {
            do {
                _ = try await remote(exitStatus: status).install(change, serverID: serverID)
                XCTFail("exit \(status) didn't throw")
            } catch {
                XCTAssertEqual(error as? TmuxPluginRemoteError, mapped, "exit \(status)")
            }
        }
    }

    func testInstallReadsLoadedAndBackup() async throws {
        let result = try await remote(stdout: "loaded=1\nbackup=~/.tmux.conf.voicemux-backup-20261209120000\n")
            .install(change, serverID: serverID)
        XCTAssertEqual(result, TmuxPluginInstallResult(isLoaded: true, backupPath: "~/.tmux.conf.voicemux-backup-20261209120000"))
        let noBackup = try await remote(stdout: "loaded=0\nbackup=\n").install(change, serverID: serverID)
        XCTAssertEqual(noBackup, TmuxPluginInstallResult(isLoaded: false, backupPath: nil))
    }

    func testFakeFollowsTheEnvironment() async throws {
        XCTAssertNil(FakeTmuxPluginRemote(environment: [:]))
        let key = "VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN"

        let tpm = try XCTUnwrap(FakeTmuxPluginRemote(environment: [key: "tpm"], delay: .zero))
        let tpmProbe = try await tpm.detect(serverID: serverID)
        XCTAssertTrue(tpmProbe.hasTPM)
        guard case .install(let tpmChange) = TmuxPluginSetupPlan.make(from: tpmProbe) else { return XCTFail("tpm") }
        XCTAssertEqual(tpmChange.contextLine, "run '~/.tmux/plugins/tpm/tpm'")
        let installed = try await tpm.install(tpmChange, serverID: serverID)
        XCTAssertTrue(installed.isLoaded)

        let noTPM = try XCTUnwrap(FakeTmuxPluginRemote(environment: [key: "noTpm"], delay: .zero))
        let noTPMProbe = try await noTPM.detect(serverID: serverID)
        XCTAssertFalse(noTPMProbe.hasTPM)
        XCTAssertTrue(noTPMProbe.hasGit)

        let loaded = try XCTUnwrap(FakeTmuxPluginRemote(environment: [key: "installed"], delay: .zero))
        let loadedProbe = try await loaded.detect(serverID: serverID)
        XCTAssertEqual(TmuxPluginSetupPlan.make(from: loadedProbe), .installed)

        let failed = try XCTUnwrap(FakeTmuxPluginRemote(environment: [key: "failed"], delay: .zero))
        do {
            _ = try await failed.install(tpmChange, serverID: serverID)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TmuxPluginRemoteError, .installFailed)
        }

        let changed = try XCTUnwrap(FakeTmuxPluginRemote(
            environment: [key: "tpm", "VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN_CHANGED": "1"], delay: .zero
        ))
        do {
            _ = try await changed.install(tpmChange, serverID: serverID)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? TmuxPluginRemoteError, .configChanged)
        }
        let second = try await changed.install(tpmChange, serverID: serverID)
        XCTAssertTrue(second.isLoaded)
    }
}
