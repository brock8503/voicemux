@testable import VoiceMux
import NIOCore
import XCTest

final class VoiceMuxLogTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceMuxLogTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func makeLogger(detailed: Bool = false, maxFileBytes: Int = 2_000_000, maxFiles: Int = 5)
        -> (VoiceMuxLogger, VoiceMuxLogStore)
    {
        let defaults = UserDefaults(suiteName: "VoiceMuxLogTests-\(UUID().uuidString)")!
        let settings = VoiceMuxLogSettings(defaults: defaults)
        settings.setDetailed(detailed)
        let store = VoiceMuxLogStore(directory: directory, maxFileBytes: maxFileBytes, maxFiles: maxFiles)
        let logger = VoiceMuxLogger(
            store: store, settings: settings, subsystem: "voicemux.tests",
            now: { Date(timeIntervalSince1970: 1_796_400_000) }
        )
        return (logger, store)
    }

    private func written(_ store: VoiceMuxLogStore) -> String {
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }

    /// The logger scrubs every line itself: a token, a password and a private key never reach the file, whatever a
    /// caller passes, and a value can't spread over several lines.
    func testSecretsAreRedactedAndValuesStayOnOneLine() {
        let (logger, store) = makeLogger()
        let token = "ghp_" + String(repeating: "a", count: 36)
        let key = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----"
        logger.log(.info, .ssh, "connect.failed", [
            "window": "deploy \(token)",
            "command": "mysql password=hunter22 -u root",
            "key": key,
        ])

        let text = written(store)
        XCTAssertFalse(text.contains(token), text)
        XCTAssertFalse(text.contains("hunter22"), text)
        XCTAssertFalse(text.contains("b3BlbnNzaC1rZXktdjEAAAAA"), text)
        XCTAssertEqual(text.split(separator: "\n").count, 1, "a value spread over lines: \(text)")
        XCTAssertTrue(text.hasPrefix("2026-12-04T16:00:00.000Z info ssh connect.failed "), text)
    }

    func testAValueIsCutToItsLimit() {
        let (logger, store) = makeLogger()
        logger.log(.info, .tmux, "layout", ["layout": String(repeating: "x", count: 5000)])
        let text = written(store)
        XCTAssertLessThan(text.count, VoiceMuxLogger.maxValueLength + 100, "\(text.count) characters")
    }

    func testDebugIsRecordedOnlyWithDetailedLogging() {
        let (quiet, quietStore) = makeLogger(detailed: false)
        quiet.log(.debug, .terminal, "frame", [:])
        quiet.log(.info, .terminal, "surface.created", [:])
        XCTAssertEqual(written(quietStore).split(separator: "\n").map { $0.split(separator: " ")[3] }, ["surface.created"])

        try? FileManager.default.removeItem(at: directory)
        let (detailed, detailedStore) = makeLogger(detailed: true)
        detailed.log(.debug, .terminal, "frame", [:])
        XCTAssertTrue(written(detailedStore).contains("debug terminal frame"))
    }

    func testDetailedLoggingTurnsItselfOffAfterADay() {
        let settings = VoiceMuxLogSettings(defaults: UserDefaults(suiteName: "VoiceMuxLogTests-\(UUID().uuidString)")!)
        let start = Date(timeIntervalSince1970: 1_000_000)
        settings.setDetailed(true, now: start)
        XCTAssertTrue(settings.isDetailed(at: start.addingTimeInterval(23 * 60 * 60)))
        XCTAssertFalse(settings.isDetailed(at: start.addingTimeInterval(24 * 60 * 60 + 1)))
    }

    /// An error is logged with what caused it, so "Couldn't start dictation" carries the real reason.
    func testAnErrorIsLoggedWithItsUnderlyingChain() {
        let (logger, store) = makeLogger()
        let cause = NSError(domain: NSOSStatusErrorDomain, code: -50)
        let error = NSError(domain: "com.apple.coreaudio.avfaudio", code: 561_017_449, userInfo: [NSUnderlyingErrorKey: cause])
        logger.log(.error, .dictation, "start.failed", ["step": "audioSession"], error: error)

        let text = written(store)
        XCTAssertTrue(text.contains("error_domain=com.apple.coreaudio.avfaudio error_code=561017449"), text)
        XCTAssertTrue(text.contains("underlying1_domain=NSOSStatusErrorDomain underlying1_code=-50"), text)
    }

    /// A connect error names the host it couldn't reach, and the app's error around it says so too; the log keeps
    /// what failed, never where.
    func testAConnectErrorLogsNoHost() {
        let (logger, store) = makeLogger()
        let cause = SocketAddressError.unknown(host: "build-box.tail1234.ts.net", port: 22)
        let error = NSError(domain: "VoiceMux.SSH", code: 7, userInfo: [
            NSLocalizedDescriptionKey: "Couldn't reach kyle@build-box.tail1234.ts.net (100.64.1.2:22).",
            NSUnderlyingErrorKey: cause,
        ])
        logger.log(.error, .ssh, "server.verifyFailed", ["server": "Build"], error: error)
        logger.log(.error, .ssh, "discovery.failed", ["server": "Build"], error: cause)

        let text = written(store)
        for secret in ["build-box", "tail1234", "100.64.1.2", "kyle"] {
            XCTAssertFalse(text.contains(secret), "\(secret) in \(text)")
        }
        XCTAssertTrue(text.contains("error_domain=VoiceMux.SSH error_code=7 error_type=NSError"), text)
        XCTAssertTrue(text.contains("underlying1_type=SocketAddressError underlying1_case=unknown"), text)
        XCTAssertTrue(text.contains("error_type=SocketAddressError error_case=unknown"), text)
    }

    /// URLSession names the server in some of its errors, as a certificate it doesn't trust; the log doesn't.
    func testAURLErrorLogsNoURL() {
        let (logger, store) = makeLogger()
        let error = URLError(.serverCertificateUntrusted, userInfo: [
            NSLocalizedDescriptionKey: "The certificate for this server is invalid. You might be connecting to a "
                + "server that is pretending to be \u{201C}build-box.example\u{201D}.",
            NSURLErrorFailingURLStringErrorKey: "https://build-box.example:8443/Users/kyle/notes.md",
        ])
        logger.log(.error, .terminal, "preview.loadFailed", ["kind": "localhost"], error: error)

        let text = written(store)
        for secret in ["build-box", "8443", "kyle", "notes.md", "https"] {
            XCTAssertFalse(text.contains(secret), "\(secret) in \(text)")
        }
        XCTAssertTrue(text.contains("error_domain=NSURLErrorDomain error_code=-1202"), text)
    }

    /// An error of the app's own that quotes what tmux was asked logs only which case it was.
    func testAnErrorWithAPayloadLogsItsCaseNotItsText() {
        let (logger, store) = makeLogger()
        logger.log(.error, .tmux, "command.failed", [:], error: LoggedCommandError.refused("send-keys -t %3 secret words"))
        logger.log(.error, .tmux, "command.failed", [:], error: LoggedCommandError.closed)

        let text = written(store)
        XCTAssertFalse(text.contains("secret"), text)
        XCTAssertFalse(text.contains("send-keys"), text)
        XCTAssertTrue(text.contains("error_type=LoggedCommandError error_case=refused"), text)
        XCTAssertTrue(text.contains("error_type=LoggedCommandError error_case=closed"), text)
        XCTAssertEqual(VoiceMuxLogger.errorLabel(LoggedCommandError.refused("send-keys secret")), "LoggedCommandError.refused")
    }

    func testTheRingKeepsTheNewestFilesUpToItsCap() {
        let (logger, store) = makeLogger(maxFileBytes: 200, maxFiles: 3)
        for index in 0..<40 { logger.log(.info, .app, "tick", ["n": index]) }

        let files = store.files()
        XCTAssertEqual(files.count, 3)
        let text = written(store)
        XCTAssertTrue(text.contains("n=39"), text)
        XCTAssertFalse(text.contains("n=0\n"), "the oldest file was kept")
    }

    func testClearingRemovesTheFilesAndLoggingGoesOn() {
        let (logger, store) = makeLogger()
        logger.log(.info, .app, "before", [:])
        store.flush()
        store.clear()
        XCTAssertEqual(store.files(), [])
        logger.log(.info, .app, "after", [:])
        XCTAssertTrue(written(store).contains("app after"))
    }

    /// With Detailed Logging on, typing writes no line per key: five keys and fifty leave the same lines, so neither
    /// a password's length nor its key timing reaches the log.
    @MainActor func testTypingWritesNoLinePerKeyWithDetailedLogging() {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store

        func linesAfterTyping(_ count: Int) -> Int {
            store.clear()
            let view = GhosttyTerminalResponderUIView(trackpadDriver: GhosttyKeyboardCursorTrackpadDriver())
            view.update(
                isEnabled: true,
                wantsFirstResponder: true,
                activationToken: 1,
                sendText: { _ in true },
                sendPaste: { _ in true },
                sendKeyEvent: { _ in true }
            )
            for _ in 0..<count {
                view.insertText("x")
                view.deleteBackward()
                view.insertText("y")
            }
            return written(store).split(separator: "\n").count
        }

        XCTAssertEqual(linesAfterTyping(5), linesAfterTyping(50))
    }

    /// Detailed Logging's typing line: one per burst, written once typing stops or moves to another pane.
    func testABurstOfTypingIsOneLineWrittenWhenItStopsOrMovesPane() {
        final class Recorder: @unchecked Sendable {
            var lines: [String] = []
            var pending: [@Sendable () -> Void] = []
        }
        let recorder = Recorder()
        let burst = GhosttyInputBurstLog(
            schedule: { _, work in recorder.pending.append(work) },
            write: { recorder.lines.append($0) }
        )
        let first = UUID()
        let second = UUID()

        for _ in 0..<3 { burst.record(pane: first, bytes: 1, accepted: true) }
        XCTAssertEqual(recorder.lines, [])
        burst.record(pane: second, bytes: 4, accepted: false)
        XCTAssertEqual(recorder.lines.count, 1)
        XCTAssertTrue(recorder.lines[0].hasPrefix("input.burst keys=3 bytes=3 rejected=0 "), recorder.lines[0])
        XCTAssertTrue(recorder.lines[0].hasSuffix(" reason=paneSwitch"), recorder.lines[0])

        // Only the last key's idle timer finds typing stopped.
        for work in recorder.pending { work() }
        XCTAssertEqual(recorder.lines.count, 2)
        XCTAssertTrue(recorder.lines[1].hasPrefix("input.burst keys=1 bytes=4 rejected=1 "), recorder.lines[1])
        XCTAssertTrue(recorder.lines[1].hasSuffix(" reason=idle"), recorder.lines[1])
    }

    /// The composer's layout passes, one per draft edit, write no line each with Detailed Logging on: five edits and
    /// fifty leave the same lines, so the draft's typing rhythm stays out of the log.
    func testComposerPassesWriteNoLinePerEditWithDetailedLogging() {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let store = VoiceMuxLogger.shared.store

        func linesAfterEdits(_ count: Int) -> Int {
            store.clear()
            for _ in 0..<count {
                GhosttyRuntimeTrace.composerUpdatePass(evals: 1, startedAt: GhosttyRuntimeTrace.nowNanos())
            }
            return written(store).split(separator: "\n").count
        }

        XCTAssertEqual(linesAfterEdits(5), linesAfterEdits(50))
    }

    func testABurstOfComposerPassesIsOneLineWithTheLongestAndMeanTime() {
        final class Recorder: @unchecked Sendable {
            var lines: [String] = []
            var pending: [@Sendable () -> Void] = []
        }
        let recorder = Recorder()
        let burst = GhosttyComposerUpdateBurstLog(
            schedule: { _, work in recorder.pending.append(work) },
            write: { recorder.lines.append($0) }
        )

        for milliseconds in [2.0, 10.0, 3.0] { burst.record(passMilliseconds: milliseconds) }
        XCTAssertEqual(recorder.lines, [])
        for work in recorder.pending { work() }

        XCTAssertEqual(recorder.lines, ["composer.burst passes=3 max_ms=10.000 mean_ms=5.000 reason=idle"])
    }

    /// A per-chunk latency line costs nothing with Detailed Logging on and no latency launch variable: its message is
    /// never built. A milestone is still built and recorded.
    func testDetailedLoggingBuildsOnlyLatencyMilestones() {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        XCTAssertFalse(GhosttyRuntimeTrace.latencyEnabled, "run without VOICEMUX_TRACE_LATENCY")

        var built: [String] = []
        func message(_ text: String) -> String {
            built.append(text)
            return text
        }
        GhosttyRuntimeTrace.latency(message("ssh.channelRead bytes=1"))
        XCTAssertEqual(built, [])

        let store = VoiceMuxLogger.shared.store
        store.clear()
        GhosttyRuntimeTrace.latencyMilestone(message("debugLatencyProbe.splitRight submit"))
        XCTAssertEqual(built, ["debugLatencyProbe.splitRight submit"])
        XCTAssertTrue(written(store).contains("latency debugLatencyProbe.splitRight submit"))
    }

    /// Without a developer's launch variable, a trace counts terminal bytes rather than showing them.
    func testTracePreviewsCountBytesInsteadOfShowingThem() {
        XCTAssertEqual(GhosttyRuntimeTrace.tracePreview(Data("secret output".utf8)), "[13 bytes]")
        XCTAssertEqual(GhosttyRuntimeTrace.keyCodeLabel(4), "-")
    }

    /// The UI tests' tap keeps only the events they count, numbered, the newest `limit`.
    func testTheTestTapKeepsTheCountedEventsNumbered() {
        let tap = VoiceMuxLogTestTap(isEnabled: true)
        tap.record("clientSize.sent", [("cols", "83"), ("rows", "44")])
        tap.record("keyboard.shown", [("height", "300")])
        tap.record("redraw.settled", [("cause", "resize"), ("ended", "quiet")])
        XCTAssertEqual(tap.text, "1 clientSize.sent cols=83 rows=44\n2 redraw.settled cause=resize ended=quiet")

        for _ in 0..<VoiceMuxLogTestTap.limit { tap.record("pane.resized", []) }
        let lines = tap.text.split(separator: "\n")
        XCTAssertEqual(lines.count, VoiceMuxLogTestTap.limit)
        XCTAssertEqual(lines.last, "\(VoiceMuxLogTestTap.limit + 2) pane.resized")

        let off = VoiceMuxLogTestTap(isEnabled: false)
        off.record("clientSize.sent", [])
        XCTAssertEqual(off.text, "")
    }
}

private enum LoggedCommandError: LocalizedError {
    case refused(String)
    case closed

    var errorDescription: String? {
        switch self {
        case .refused(let command): "tmux refused \(command)."
        case .closed: "The connection closed."
        }
    }
}
