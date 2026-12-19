import Foundation
import XCTest

/// Opt-in live test of the debug stream: with "Share debug info with this server" on, the app's log reaches
/// `.cache/voicemux/debug/<client>/app.log` on the server, and a request set on `@voicemux-shot-<client>` comes back as
/// `shots/<id>.png`. It runs through `scripts/voicemux_live_ui_test_with_cleanup.sh` and skips without it.
///
/// The live gate's sshd runs as this Mac's user, so the server's home is the simulator host's home, and the test reads
/// the uploaded files there directly. The request is typed into the pane's shell, as an agent on the server would set
/// it. The client folder the run made is removed afterwards.
final class DebugStreamLiveUITests: VoiceMuxUITestCase {
    private struct LiveSSHConfiguration: Decodable {
        var displayName: String?
        let host: String
        var port: String?
        let username: String
        var tmuxExecutablePath: String?
    }

    private var harness: LiveSSHHarness { LiveSSHHarness(testName: name) }
    private var acceptedHostKey = false
    private var restarted = false
    private var clientFolder: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard harness.runDirectory != nil, harness.fieldsIfEnabled() != nil else {
            throw XCTSkip("Run the live debug stream test through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux sessions as soon as it ends; a running app would reattach.
        app?.terminate()
        if let clientFolder { try? FileManager.default.removeItem(at: clientFolder) }
        super.tearDown()
    }

    func testLiveTheLogAndAScreenshotReachTheServer() throws {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let hostHome = try XCTUnwrap(
            ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"], "no simulator host home to read the server's"
        )
        let debugRoot = URL(fileURLWithPath: hostHome).appendingPathComponent(".cache/voicemux/debug")
        let before = logSizes(under: debugRoot)
        let ssh = try startLiveSession(fields: fields)

        // The launch line was written before the connection, so it arrives from the held lines.
        let folder = try XCTUnwrap(
            waitForClientFolder(under: debugRoot, before: before, timeout: 30),
            "no client folder's app.log took this launch's log"
        )
        clientFolder = folder
        let log = (try? String(contentsOf: folder.appendingPathComponent("app.log"), encoding: .utf8)) ?? ""
        XCTAssertTrue(log.contains(" info app launch "), "app.log has no launch line")

        let id = Self.requestID()
        let tmux = ssh.tmuxExecutablePath ?? "tmux"
        typeIntoTerminal("\(tmux) set-option -s @voicemux-shot-\(folder.lastPathComponent) \(id)")

        let shots = folder.appendingPathComponent("shots")
        let png = shots.appendingPathComponent("\(id).png")
        let error = shots.appendingPathComponent("\(id).error")
        let answered = waitUntil(timeout: 20) {
            FileManager.default.fileExists(atPath: png.path) || FileManager.default.fileExists(atPath: error.path)
        }
        attachScreenshot(named: "after-shot-request")
        XCTAssertTrue(answered, "no answer to request \(id)")
        if let reason = try? String(contentsOf: error, encoding: .utf8) {
            XCTFail("the app answered with an error: \(reason)")
        }
        // The app uploads to <id>.png.part and renames it, so a .png that exists is whole.
        let data = try Data(contentsOf: png)
        XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "not a PNG")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: shots.appendingPathComponent("\(id).png.part").path),
            "the upload's .part file stayed"
        )
    }

    // MARK: Server files

    /// Each client folder's app.log size, or -1 for a folder without one.
    private func logSizes(under root: URL) -> [String: Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var sizes: [String: Int] = [:]
        for name in names {
            let log = root.appendingPathComponent(name).appendingPathComponent("app.log")
            let attributes = try? FileManager.default.attributesOfItem(atPath: log.path)
            sizes[name] = attributes?[.size] as? Int ?? -1
        }
        return sizes
    }

    /// The client folder whose app.log is new or grew since `before` and holds a launch line.
    private func waitForClientFolder(under root: URL, before: [String: Int], timeout: TimeInterval) -> URL? {
        var found: URL?
        _ = waitUntil(timeout: timeout) {
            for (name, size) in logSizes(under: root) where size > (before[name] ?? -1) {
                let folder = root.appendingPathComponent(name)
                let log = try? String(contentsOf: folder.appendingPathComponent("app.log"), encoding: .utf8)
                if log?.contains(" info app launch ") == true {
                    found = folder
                    return true
                }
            }
            return false
        }
        return found
    }

    /// A request id as the spec gives it: `YYYYmmdd-HHMMSS-<4 hex>`.
    private static func requestID() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: Date()))-\(String(format: "%04x", Int.random(in: 0..<0x10000)))"
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return condition()
    }

    // MARK: Live SSH

    /// Seeds the live server, turns its debug switch on, attaches a new `voicemux-latency-debug-<uuid>` session and
    /// waits for its terminal.
    private func startLiveSession(fields: [String: String]) throws -> LiveSSHConfiguration {
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-latency-debug-\(UUID().uuidString.lowercased().prefix(8))"
        try recordSession(session)

        app.launchEnvironment["VOICEMUX_DEBUG_SEED_CONNECTION"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_NAME"] = ssh.displayName ?? "Live SSH"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = ssh.host
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_PORT"] = ssh.port ?? "22"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_USERNAME"] = ssh.username
        if let tmux = ssh.tmuxExecutablePath {
            app.launchEnvironment["VOICEMUX_DEBUG_TMUX_EXECUTABLE_PATH"] = tmux
        }
        // XCTest records the launch environment in the result bundle, so the app reads the credential from the
        // file itself; only the path is passed.
        app.launchEnvironment["VOICEMUX_DEBUG_CREDENTIALS_FILE"] = sshConfigurationPath
        app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = session
        app.launchEnvironment["VOICEMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        app.launchArguments += LiveSSHLaunch.skipsFirstRun
        app.launch()

        turnOnDebugSharing()
        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return ssh
    }

    /// Opens the seeded server's form from Home, turns "Share debug info with this server" on, and closes it.
    private func turnOnDebugSharing() {
        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitToExist(timeout: 15), "no server on Home")
        for _ in 0..<3 where !server.isHittable { app.swipeUp() }
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
        let edit = app.buttons["library.server.edit"]
        XCTAssertTrue(edit.waitToExist(timeout: 5), "no Edit on the server")
        edit.tap()

        let toggle = app.switches["server.sharesDebugInfo"]
        _ = toggle.waitToExist(timeout: 3)
        for _ in 0..<5 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitToExist(timeout: 3), "no debug info switch")
        if toggle.value as? String != "1" { toggle.switches.firstMatch.tap() }
        XCTAssertEqual(toggle.value as? String, "1", "the debug info switch didn't turn on")
        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 10), "the server form didn't close")
        let back = app.navigationBars.buttons.firstMatch
        if !app.descendants(matching: .any)["library.session.resume"].firstMatch.exists, back.exists { back.tap() }
    }

    private func waitForTerminalInput(timeout: TimeInterval, expectedHostKey: String?) {
        let deadline = Date().addingTimeInterval(timeout)
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        while Date() < deadline {
            if app.descendants(matching: .any)["terminal.input.ready"].exists { return }
            if failed.firstMatch.exists {
                if trustExpectedHostKeyIfAsked(expectedHostKey) || restartEndedSession() {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                    continue
                }
                XCTFail(failed.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }.joined(separator: " / "))
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("Timed out waiting for the live terminal's input.")
    }

    /// Trusts the server's key only when the panel shows the fingerprint the harness expects.
    private func trustExpectedHostKeyIfAsked(_ expected: String?) -> Bool {
        guard app.staticTexts["Check this server’s key"].exists else { return false }
        guard let expected, !acceptedHostKey else { return acceptedHostKey }
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed").allElementsBoundByIndex
            .map { $0.label }
        guard shown.contains(expected) else {
            XCTFail("Refusing to trust a host key other than the expected fingerprint.")
            return false
        }
        let trust = app.buttons["terminal.status.hostKey.updateTrust"].exists
            ? app.buttons["terminal.status.hostKey.updateTrust"]
            : app.buttons["Trust Server"]
        guard trust.waitForExistence(timeout: 2) else { return false }
        trust.tap()
        acceptedHostKey = true
        return true
    }

    /// The new session does not exist yet, so the app reports it ended; Restart creates it. Only the first open.
    private func restartEndedSession() -> Bool {
        guard !restarted, app.staticTexts["Session Ended"].exists, app.buttons["Restart"].exists else { return false }
        app.buttons["Restart"].tap()
        restarted = true
        return true
    }

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^voicemux-latency-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let path = harness.recordPath("sessions") else {
            throw LiveSSHHarness.Error(
                description: "Cannot record the live tmux session for cleanup; refusing to create it."
            )
        }
        try harness.append("\(session)\n", to: path)
    }

    private func typeIntoTerminal(_ command: String) {
        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        }
        // A leading space keeps the command out of the shell's history.
        app.typeText(" \(command)\n")
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
