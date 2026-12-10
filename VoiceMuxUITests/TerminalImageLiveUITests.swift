import Foundation
import XCTest
import zlib

/// Opt-in live tests: `chafa` on the live SSH host prints a Kitty graphics image through tmux, and tapping it opens the
/// full-screen preview; a program's graphics query gets the terminal's reply. They run through
/// `scripts/voicemux_live_ui_test_with_cleanup.sh` and skip without it.
///
/// The host needs `chafa` and `python3`. tmux drops image escapes unless the pane allows passthrough, so each test
/// turns it on for its own pane.
///
/// Each test attaches its own tmux session, `voicemux-image-live-<uuid>`, recorded in the harness's cleanup
/// manifest so the harness removes it.
final class TerminalImageLiveUITests: VoiceMuxUITestCase {
    private struct LiveSSHConfiguration: Decodable {
        var displayName: String?
        let host: String
        var port: String?
        let username: String
        var tmuxExecutablePath: String?
    }

    private var harness: LiveSSHHarness { LiveSSHHarness(testName: name) }
    private var acceptedHostKey = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard harness.runDirectory != nil, harness.fieldsIfEnabled() != nil else {
            throw XCTSkip("Run the live image tests through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux session as soon as it ends; a running app would reattach.
        app?.terminate()
        super.tearDown()
    }

    func testLiveChafaImageOpensPreview() throws {
        try assertImageOpensPreview(tool: "chafa") { png in
            "chafa -f kitty --passthrough tmux \(png)"
        }
    }

    /// A program's Kitty graphics query gets the pane terminal's reply back through tmux. The harness captures the
    /// pane when the test ends and fails the run unless it shows `REPLY-OK`, which the typed line does not contain.
    func testLiveGraphicsQueryGetsReply() throws {
        let (ssh, session) = try startLiveSession()
        let script = "/tmp/voicemux-image-live-\(UUID().uuidString.lowercased()).py"
        let tmux = ssh.tmuxExecutablePath ?? "tmux"
        typeIntoTerminal(
            "\(tmux) set -p allow-passthrough on; printf %s \(Data(Self.graphicsQueryScript.utf8).base64EncodedString())"
                + " | base64 -d > \(script); clear; python3 -I \(script); rm -f \(script)"
        )
        hideKeyboard()
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        attachScreenshot(named: "graphics-query-reply")
        recordPaneExpectation(session: session, marker: "REPLY-OK")
    }

    /// Not an image, but the same live pane: scrolled up through `seq` output, the scroll to bottom button shows;
    /// tapping it returns the pane to its newest line and the button goes.
    func testLiveScrollToBottomButtonReturnsToTheBottom() throws {
        _ = try startLiveSession()
        typeIntoTerminal("clear; seq 1 400")
        hideKeyboard()
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertFalse(button.exists, "the button shows at the bottom")
        let screen = app.otherElements["terminal.screen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 5), "no terminal screen")
        screen.swipeDown(velocity: .slow)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "scrolling up did not show the button")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachScreenshot(named: "scroll-to-bottom-shown")

        button.tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: button)], timeout: 5),
            .completed,
            "the button stayed after returning to the bottom"
        )
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachScreenshot(named: "scroll-to-bottom-hidden")
    }

    /// Sends a passthrough-wrapped Kitty graphics query and prints REPLY-OK if the terminal answers within 3 s.
    private static let graphicsQueryScript = #"""
    import os, select, sys, termios, time, tty
    QUERY = b"\x1bPtmux;\x1b\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\x1b\\\x1b\\"
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    got = b""
    try:
        tty.setraw(fd)
        os.write(sys.stdout.fileno(), QUERY)
        deadline = time.monotonic() + 3
        while b"_Gi=31;OK" not in got:
            left = deadline - time.monotonic()
            if left <= 0:
                break
            ready, _, _ = select.select([fd], [], [], left)
            if not ready:
                break
            got += os.read(fd, 1024)
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
    print("REPLY-OK" if b"_Gi=31;OK" in got else "NO-REPLY")
    """#

    // MARK: Flow

    /// Writes a test PNG on the host, clears the pane and prints the PNG with `command`, then taps the image, checks
    /// the preview opens, closes it, and checks the preview is gone and the keyboard stayed down.
    private func assertImageOpensPreview(tool: String, command: (String) -> String) throws {
        let (ssh, _) = try startLiveSession()
        let png = "/tmp/voicemux-image-live-\(UUID().uuidString.lowercased()).png"
        let base64 = Self.quadrantPNG(side: 240).base64EncodedString()
        let tmux = ssh.tmuxExecutablePath ?? "tmux"

        typeIntoTerminal(
            "\(tmux) set -p allow-passthrough on; printf %s \(base64) | base64 -d > \(png); "
                + "clear; printf '\\n\\n\\n\\n\\n\\n\\n\\n'; \(command(png)); rm -f \(png)"
        )
        hideKeyboard()
        // The image is drawn from the cursor: the left edge, eight rows down, below the breadcrumb that overlaps
        // the top rows.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attachScreenshot(named: "\(tool)-inline")

        let screen = app.otherElements["terminal.screen"]
        XCTAssertTrue(screen.waitForExistence(timeout: 5), "no terminal screen")
        let frame = screen.frame
        // The image is 240 px, at least 80 points on any simulator, and eight rows are under 200 points.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.minX + 40, dy: frame.minY + 220))
            .tap()

        let preview = app.descendants(matching: .any)["terminal.imagePreview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "tapping the \(tool) image did not open the preview")
        attachScreenshot(named: "\(tool)-preview")

        // The drawer closes with a swipe down from its header.
        let title = app.descendants(matching: .any)["terminal.imagePreview.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3), "the preview has no header")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: preview)], timeout: 5),
            .completed,
            "the preview did not close"
        )
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(isKeyboardOnScreen, "closing the preview brought up the keyboard")
        attachScreenshot(named: "\(tool)-closed")
    }

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `voicemux-image-live-<uuid>` session and waits for its terminal.
    private func startLiveSession() throws -> (LiveSSHConfiguration, String) {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-image-live-\(UUID().uuidString.lowercased())"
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
        app.launch()

        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return (ssh, session)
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
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed").allElementsBoundByIndex.map { $0.label }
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

    private var restarted = false

    /// The new session does not exist yet, so the app reports it ended; Restart creates it.
    private func restartEndedSession() -> Bool {
        guard !restarted, app.staticTexts["Session Ended"].exists, app.buttons["Restart"].exists else { return false }
        app.buttons["Restart"].tap()
        restarted = true
        return true
    }

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^voicemux-image-live-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let path = harness.recordPath("sessions") else {
            throw LiveSSHHarness.Error(description: "Cannot record the live tmux session for cleanup; refusing to create it.")
        }
        try harness.append("\(session)\n", to: path)
    }

    /// Asks the harness to capture the session's first pane, history included, when the test ends and fail the
    /// run unless it contains `marker`.
    private func recordPaneExpectation(session: String, marker: String) {
        guard let path = harness.recordPath("expectations") else {
            XCTFail("Live tmux expectations need the cleanup harness's run directory.")
            return
        }
        do {
            try harness.append("pane-index-history-contains\t\(session)\t1\t\(marker)\n", to: path)
        } catch {
            XCTFail("Failed to record the pane expectation: \(error)")
        }
    }

    // MARK: Keyboard and screenshots

    private func typeIntoTerminal(_ command: String) {
        waitForLiveTerminalInputReady(timeout: 10)
        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        }
        // A leading space keeps the command out of the shell's history.
        app.typeText(" \(command)\n")
    }

    private func hideKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        app.buttons["terminal.keyboard"].tap()
        let deadline = Date().addingTimeInterval(5)
        while isKeyboardOnScreen, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertFalse(isKeyboardOnScreen, "the keyboard did not hide")
    }

    private var isKeyboardOnScreen: Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return false }
        let frame = keyboard.frame
        return frame.height > 100 && frame.intersects(app.frame)
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Test image

    /// A `side` x `side` PNG in red, green, blue and yellow quadrants, small enough to type: an 8-bit palette image
    /// whose rows deflate to almost nothing.
    static func quadrantPNG(side: Int) -> Data {
        let half = side / 2
        var raw = Data(capacity: (side + 1) * side)
        for y in 0..<side {
            raw.append(0) // filter: none
            for x in 0..<side {
                raw.append(UInt8((y < half ? 0 : 2) + (x < half ? 0 : 1)))
            }
        }
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var header = Data()
        header.appendBigEndian(UInt32(side))
        header.appendBigEndian(UInt32(side))
        header.append(contentsOf: [8, 3, 0, 0, 0]) // 8-bit, palette, deflate, adaptive filters, no interlace
        png.appendChunk("IHDR", header)
        png.appendChunk("PLTE", Data([0xE0, 0x30, 0x30, 0x30, 0xB0, 0x40, 0x30, 0x60, 0xE0, 0xF0, 0xD0, 0x30]))
        png.appendChunk("IDAT", zlibCompress(raw))
        png.appendChunk("IEND", Data())
        return png
    }

    private static func zlibCompress(_ data: Data) -> Data {
        var length = compressBound(uLong(data.count))
        var output = [UInt8](repeating: 0, count: Int(length))
        let status = data.withUnsafeBytes { input in
            compress2(&output, &length, input.bindMemory(to: Bytef.self).baseAddress, uLong(data.count), 9)
        }
        precondition(status == Z_OK, "zlib compress failed: \(status)")
        return Data(output.prefix(Int(length)))
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendChunk(_ type: String, _ body: Data) {
        let typed = Data(type.utf8) + body
        appendBigEndian(UInt32(body.count))
        append(typed)
        let crc = typed.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(typed.count)) }
        appendBigEndian(UInt32(crc))
    }
}
