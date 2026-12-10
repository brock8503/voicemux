import Foundation

enum TmuxPluginRemoteError: Error, Equatable {
    /// The app has no copy of the script.
    case missingScript
    /// Detect printed something that isn't a report.
    case unreadableReport
    /// The config changed since detect read it; nothing was written.
    case configChanged
    /// The clone couldn't fetch the plugin; the config was put back.
    case cloneFailed
    /// TPM's install couldn't fetch the plugin; the config was put back.
    case installFailed
    /// The config couldn't be backed up or written.
    case writeFailed
    /// The config couldn't be put back after a failure; its backup is kept.
    case restoreFailed
    case exit(Int)
}

struct TmuxPluginInstallResult: Equatable, Sendable {
    /// tmux has the plugin's options after sourcing the config.
    let isLoaded: Bool
    /// Where the old config was copied, with `~`, or nil when there was none.
    let backupPath: String?
}

/// Runs `tmux_plugin_setup.sh` on a saved server.
@MainActor protocol TmuxPluginRemote {
    func detect(serverID: SavedServer.ID) async throws -> TmuxPluginProbe
    func install(_ change: TmuxPluginChange, serverID: SavedServer.ID) async throws -> TmuxPluginInstallResult
}

/// Runs the bundled script over the server's SSH connection. Never logs the command, the config or a path.
@MainActor struct LiveTmuxPluginRemote: TmuxPluginRemote {
    typealias Run = @MainActor (SavedServer.ID, String, Data?) async throws -> VoiceMuxSSHExecResult

    private let script: String?
    private let tmuxProgram: @MainActor (SavedServer.ID) -> String?
    private let run: Run

    init(model: VoiceMuxRootModel, bundle: Bundle = .main) {
        self.init(
            script: try? Self.bundledScript(bundle: bundle),
            tmuxProgram: { [weak model] in model?.library.server(id: $0)?.tmuxExecutablePath }
        ) { [weak model] serverID, command, stdin in
            guard let model else { throw CancellationError() }
            return try await model.runSSHCommand(onServer: serverID, command: command, stdin: stdin)
        }
    }

    /// `tmuxProgram` is the server's own tmux path, if it has one.
    init(
        script: String?,
        tmuxProgram: @escaping @MainActor (SavedServer.ID) -> String? = { _ in nil },
        run: @escaping Run
    ) {
        self.script = script
        self.tmuxProgram = tmuxProgram
        self.run = run
    }

    static func bundledScript(bundle: Bundle) throws -> String {
        guard let url = bundle.url(forResource: "tmux_plugin_setup", withExtension: "sh") else {
            throw TmuxPluginRemoteError.missingScript
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// `sh -c` with the script, then each argument single-quoted. Ahead of the script, PATH gains the folders
    /// package managers install to, as when the app runs tmux, and `tmux_program` is the server's own tmux.
    static func command(script: String, arguments: [String], tmuxProgram: String?) throws -> String {
        var prelude = "PATH=\"${PATH:+$PATH:}\(RemoteProgramCommand.fallbackPath)\"; export PATH\n"
        if let tmuxProgram { prelude += "tmux_program=\(quote(tmuxProgram))\n" }
        let quoted = ([prelude + script] + arguments).map(quote)
        return "exec sh -c \(quoted[0]) voicemux-setup \(quoted.dropFirst().joined(separator: " "))"
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func detect(serverID: SavedServer.ID) async throws -> TmuxPluginProbe {
        let result = try await perform(["detect"], stdin: nil, serverID: serverID, stage: "detect")
        guard result.exitStatus == 0, let probe = TmuxPluginProbe(report: result.stdout) else {
            let error = result.exitStatus == 0 ? TmuxPluginRemoteError.unreadableReport : .exit(result.exitStatus)
            VoiceMuxLog.error(.settings, "setup.tmuxPlugin.failed", ["stage": "detect"], error: error)
            throw error
        }
        VoiceMuxLog.info(.settings, "setup.tmuxPlugin.detected", [
            "tpm": "\(probe.hasTPM)", "installed": "\(probe.isLoaded)",
            "config": probe.configLocation.rawValue, "git": "\(probe.hasGit)",
        ])
        return probe
    }

    func install(_ change: TmuxPluginChange, serverID: SavedServer.ID) async throws -> TmuxPluginInstallResult {
        let arguments = ["install", change.configSum, change.method.rawValue, TmuxPluginSource.cloneURL]
        let result = try await perform(
            arguments, stdin: Data(change.newConfigText.utf8), serverID: serverID, stage: "install"
        )
        let error: TmuxPluginRemoteError? = switch result.exitStatus {
        case 0: nil
        case 3: .configChanged
        case 4: .cloneFailed
        case 5: .installFailed
        case 6: .writeFailed
        case 7: .restoreFailed
        default: .exit(result.exitStatus)
        }
        if let error {
            VoiceMuxLog.error(
                .settings, "setup.tmuxPlugin.failed", ["stage": "install", "status": "\(result.exitStatus)"], error: error
            )
            throw error
        }
        var fields: [String: String] = [:]
        for line in String(decoding: result.stdout, as: UTF8.self).split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        VoiceMuxLog.info(.settings, "setup.tmuxPlugin.installed", ["method": change.method.rawValue])
        return TmuxPluginInstallResult(
            isLoaded: fields["loaded"] == "1",
            backupPath: fields["backup"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private func perform(
        _ arguments: [String], stdin: Data?, serverID: SavedServer.ID, stage: String
    ) async throws -> VoiceMuxSSHExecResult {
        do {
            guard let script else { throw TmuxPluginRemoteError.missingScript }
            let command = try Self.command(script: script, arguments: arguments, tmuxProgram: tmuxProgram(serverID))
            return try await run(serverID, command, stdin)
        } catch {
            if !(error is CancellationError) {
                VoiceMuxLog.error(.settings, "setup.tmuxPlugin.failed", ["stage": stage], error: error)
            }
            throw error
        }
    }
}

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
/// The script's answers for UI tests, from `VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN`: `tpm`, `noTpm`, `installed` or
/// `failed` (TPM's install can't fetch the plugin). With `VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN_CHANGED=1` the first
/// install finds the config changed.
@MainActor final class FakeTmuxPluginRemote: TmuxPluginRemote {
    private enum Outcome: String { case tpm, noTpm, installed, failed }

    private let outcome: Outcome
    private let delay: Duration
    private var reportsChange: Bool

    init?(environment: [String: String], delay: Duration = .milliseconds(300)) {
        guard let outcome = environment["VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN"].flatMap(Outcome.init(rawValue:)) else {
            return nil
        }
        self.outcome = outcome
        self.delay = delay
        self.reportsChange = environment["VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN_CHANGED"] == "1"
    }

    func detect(serverID: SavedServer.ID) async throws -> TmuxPluginProbe {
        try await Task.sleep(for: delay)
        let hasTPM = outcome != .noTpm
        let text = hasTPM ? "set -g mouse on\nrun '~/.tmux/plugins/tpm/tpm'\n" : "set -g mouse on\n"
        let report = """
        config=~/.tmux.conf
        configLocation=home
        configSum=1234 \(text.utf8.count)
        configBytes=\(text.utf8.count)
        pluginsDir=~/.tmux/plugins
        tpm=\(hasTPM ? 1 : 0)
        pluginDir=0
        loaded=\(outcome == .installed ? 1 : 0)
        git=1
        tmux=1
        --config--
        \(text)
        """
        guard let probe = TmuxPluginProbe(report: Data(report.utf8)) else { throw TmuxPluginRemoteError.unreadableReport }
        return probe
    }

    func install(_ change: TmuxPluginChange, serverID: SavedServer.ID) async throws -> TmuxPluginInstallResult {
        try await Task.sleep(for: delay)
        if reportsChange {
            reportsChange = false
            throw TmuxPluginRemoteError.configChanged
        }
        if outcome == .failed { throw TmuxPluginRemoteError.installFailed }
        return TmuxPluginInstallResult(isLoaded: true, backupPath: "~/.tmux.conf.voicemux-backup-20261210090000")
    }
}
#endif
