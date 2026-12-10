@testable import VoiceMux
import XCTest

final class TmuxPluginSetupPlanTests: XCTestCase {
    private let pluginLine = "set -g @plugin 'brock8503/tmux-voicemux-plugin'"
    private let tpmRun = "run '~/.tmux/plugins/tpm/tpm'"

    /// A detect report, as the script prints it, with `overrides` replacing its fields.
    private func report(_ overrides: [String: String] = [:], text: String = "") -> Data {
        var fields: [(String, String)] = [
            ("config", "~/.tmux.conf"), ("configLocation", "home"), ("configSum", "123 45"),
            ("configBytes", "\(text.utf8.count)"), ("pluginsDir", "~/.tmux/plugins"), ("tpm", "1"),
            ("pluginDir", "0"), ("loaded", "0"), ("git", "1"), ("tmux", "1"),
        ]
        fields = fields.map { ($0.0, overrides[$0.0] ?? $0.1) }
        let head = fields.map { "\($0.0)=\($0.1)\n" }.joined()
        return Data((head + "--config--\n" + text).utf8)
    }

    private func probe(_ overrides: [String: String] = [:], text: String = "") throws -> TmuxPluginProbe {
        try XCTUnwrap(TmuxPluginProbe(report: report(overrides, text: text)))
    }

    private func change(_ overrides: [String: String] = [:], text: String = "") throws -> TmuxPluginChange {
        guard case .install(let change) = TmuxPluginSetupPlan.make(from: try probe(overrides, text: text)) else {
            XCTFail("not an install plan")
            throw CancellationError()
        }
        return change
    }

    func testTheRepositoryIsOneConstant() {
        XCTAssertEqual(TmuxPluginSource.repository, "brock8503/tmux-voicemux-plugin")
        XCTAssertEqual(TmuxPluginSource.pluginLine, pluginLine)
        XCTAssertEqual(TmuxPluginSource.cloneURL, "https://github.com/brock8503/tmux-voicemux-plugin")
    }

    func testParsesADetectReport() throws {
        let probe = try probe(
            ["configLocation": "xdg", "config": "~/.config/tmux/tmux.conf", "tpm": "0", "pluginDir": "1", "git": "0"],
            text: "set -g mouse on\n=x\n--config--\n"
        )
        XCTAssertEqual(probe.configPath, "~/.config/tmux/tmux.conf")
        XCTAssertEqual(probe.configLocation, .xdg)
        XCTAssertEqual(probe.configSum, "123 45")
        XCTAssertEqual(probe.pluginsDir, "~/.tmux/plugins")
        XCTAssertEqual(probe.configText, "set -g mouse on\n=x\n--config--\n")
        XCTAssertFalse(probe.hasTPM)
        XCTAssertTrue(probe.hasPluginDir)
        XCTAssertFalse(probe.isLoaded)
        XCTAssertFalse(probe.hasGit)
        XCTAssertTrue(probe.hasTmux)
    }

    func testARefusedReportIsNil() {
        XCTAssertNil(TmuxPluginProbe(report: Data("config=~/.tmux.conf\n".utf8)))
        let missingSum = String(decoding: report(), as: UTF8.self).replacingOccurrences(of: "configSum=123 45\n", with: "")
        XCTAssertNil(TmuxPluginProbe(report: Data(missingSum.utf8)))
        XCTAssertNil(TmuxPluginProbe(report: report(["configLocation": "elsewhere"])))
    }

    func testLoadedMeansInstalled() throws {
        XCTAssertEqual(TmuxPluginSetupPlan.make(from: try probe(["loaded": "1"])), .installed)
    }

    func testWithTPMAddsThePluginLineAndRunsInstallPlugins() throws {
        let change = try change(text: "set -g mouse on\n")
        XCTAssertEqual(change.method, .tpm)
        XCTAssertEqual(change.addedLines, [pluginLine])
        XCTAssertNil(change.contextLine)
        XCTAssertEqual(change.commands, ["~/.tmux/plugins/tpm/bin/install_plugins", "tmux source-file ~/.tmux.conf"])
        XCTAssertEqual(change.newConfigText, "set -g mouse on\n\(pluginLine)\n")
        XCTAssertEqual(change.configSum, "123 45")
        XCTAssertEqual(change.configPath, "~/.tmux.conf")
    }

    func testThePluginLineGoesBeforeTPMsRunLine() throws {
        let change = try change(text: "set -g @plugin 'tmux-plugins/tpm'\n\(tpmRun)\n")
        XCTAssertEqual(change.newConfigText, "set -g @plugin 'tmux-plugins/tpm'\n\(pluginLine)\n\(tpmRun)\n")
        XCTAssertEqual(change.contextLine, tpmRun)
    }

    func testRunShellAndBackgroundFormsOfTPMsRunLineCount() throws {
        for line in ["run-shell ~/.tmux/plugins/tpm/tpm", "run -b '~/.tmux/plugins/tpm/tpm'", "  run \"~/.config/tmux/plugins/tpm/tpm\""] {
            XCTAssertEqual(try change(text: "\(line)\n").newConfigText, "\(pluginLine)\n\(line)\n", line)
        }
    }

    func testWithoutTPMClonesAndAddsARunShellLine() throws {
        let change = try change(["tpm": "0"], text: "set -g mouse on\n")
        XCTAssertEqual(change.method, .direct)
        XCTAssertEqual(change.addedLines, ["run-shell ~/.tmux/plugins/tmux-voicemux-plugin/voicemux.tmux"])
        XCTAssertEqual(change.commands, [
            "git clone --depth 1 https://github.com/brock8503/tmux-voicemux-plugin ~/.tmux/plugins/tmux-voicemux-plugin",
            "tmux source-file ~/.tmux.conf",
        ])
        XCTAssertEqual(
            change.newConfigText, "set -g mouse on\nrun-shell ~/.tmux/plugins/tmux-voicemux-plugin/voicemux.tmux\n"
        )
    }

    func testWithoutTPMAnExistingRunShellLineIsKept() throws {
        let line = "run-shell ~/.tmux/plugins/tmux-voicemux-plugin/voicemux.tmux"
        let change = try change(["tpm": "0"], text: "\(line)\n")
        XCTAssertEqual(change.addedLines, [])
        XCTAssertEqual(change.newConfigText, "\(line)\n")
    }

    func testACommentedLineIsNotAPluginLine() throws {
        let change = try change(text: "# \(pluginLine)\n")
        XCTAssertEqual(change.addedLines, [pluginLine])
    }

    func testAForkCountsAsPresent() throws {
        let change = try change(text: "set -g @plugin 'someone/tmux-voicemux-plugin'\n")
        XCTAssertEqual(change.addedLines, [])
        XCTAssertEqual(change.commands.first, "~/.tmux/plugins/tpm/bin/install_plugins")
        XCTAssertEqual(change.newConfigText, "set -g @plugin 'someone/tmux-voicemux-plugin'\n")
    }

    func testXDGPathsAppearInTheLines() throws {
        let change = try change([
            "configLocation": "xdg", "config": "~/.config/tmux/tmux.conf", "pluginsDir": "~/.config/tmux/plugins",
        ])
        XCTAssertEqual(change.commands, [
            "~/.config/tmux/plugins/tpm/bin/install_plugins", "tmux source-file ~/.config/tmux/tmux.conf",
        ])
        XCTAssertEqual(change.configPath, "~/.config/tmux/tmux.conf")
    }

    func testAMissingFinalNewlineIsAdded() throws {
        XCTAssertEqual(try change(text: "set -g mouse on").newConfigText, "set -g mouse on\n\(pluginLine)\n")
    }

    func testAMissingConfigBecomesJustTheLine() throws {
        let change = try change(["configLocation": "none", "configSum": "0 0"])
        XCTAssertEqual(change.newConfigText, "\(pluginLine)\n")
        XCTAssertEqual(change.configSum, "0 0")
    }

    func testNoTmuxAndNoGitCannotInstall() throws {
        XCTAssertEqual(TmuxPluginSetupPlan.make(from: try probe(["tmux": "0"])), .cannot(.noTmux))
        XCTAssertEqual(TmuxPluginSetupPlan.make(from: try probe(["tpm": "0", "git": "0"])), .cannot(.noGit))
        // TPM fetches with git too.
        XCTAssertEqual(TmuxPluginSetupPlan.make(from: try probe(["git": "0"])), .cannot(.noGit))
        // A plugin already on disk needs no fetch.
        if case .cannot = TmuxPluginSetupPlan.make(from: try probe(["git": "0", "pluginDir": "1"])) {
            XCTFail("the plugin is already there, so git isn't needed")
        }
    }

    func testATooLargeConfigCannotBeEdited() throws {
        XCTAssertEqual(TmuxPluginSetupPlan.make(from: try probe(["configBytes": "300000"])), .cannot(.configTooLarge))
    }
}
