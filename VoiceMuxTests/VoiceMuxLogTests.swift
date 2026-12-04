@testable import VoiceMux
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

    /// Without a developer's launch variable, a trace counts terminal bytes rather than showing them.
    func testTracePreviewsCountBytesInsteadOfShowingThem() {
        XCTAssertEqual(GhosttyRuntimeTrace.tracePreview(Data("secret output".utf8)), "[13 bytes]")
        XCTAssertEqual(GhosttyRuntimeTrace.keyCodeLabel(4), "-")
    }
}
