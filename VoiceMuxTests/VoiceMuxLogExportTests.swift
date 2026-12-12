@testable import VoiceMux
import XCTest

final class VoiceMuxLogExportTests: XCTestCase {
    private let header = VoiceMuxLaunchHeader(
        appVersion: "1.4", build: "212", ghosttyKit: "1.2.0-dev+aeb4ea8c2 release-fast", systemVersion: "iOS 26.3",
        deviceModel: "iPhone18,3", locale: "en_US", freeDiskBytes: nil
    )
    private let date = Date(timeIntervalSince1970: 1_796_400_000)
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceMuxLogExportTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testTheHeaderComesFirst() {
        let text = VoiceMuxLogExport.text(
            header: header, date: date, sessions: [], ring: "", systemLogFallback: [], reconnectLog: ""
        )
        XCTAssertTrue(text.hasPrefix("""
        VoiceMux logs
        App: 1.4 (212)
        GhosttyKit: 1.2.0-dev+aeb4ea8c2 release-fast
        System: iOS 26.3
        Device: iPhone18,3
        Locale: en_US
        Prepare microphone early: off
        Exported: 2026-12-04T16:00:00.000Z
        """), text)
    }

    /// Tokens, keys and passwords never reach the file, from whichever part they come; hosts, usernames and paths
    /// do, as they help tell what happened.
    func testSecretsAreScrubbedFromEveryPartButHostsAndPathsStay() {
        let token = "ghp_" + String(repeating: "a", count: 36)
        let text = VoiceMuxLogExport.text(
            header: header,
            date: date,
            sessions: ["Build Host (me@build.local): deploy GITHUB_TOKEN=\(token), connected"],
            ring: "2026-12-04T16:00:00.000Z warning ssh sftp.closeFailed path=/home/me/.cache/voicemux/report.pdf\n",
            systemLogFallback: ["export AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"],
            reconnectLog: "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----"
        )

        XCTAssertFalse(text.contains(token), text)
        XCTAssertFalse(text.contains("wJalrXUtnFEMI"), text)
        XCTAssertFalse(text.contains("b3BlbnNzaC1rZXktdjEAAAAA"), text)
        XCTAssertTrue(text.contains("me@build.local"), text)
        XCTAssertTrue(text.contains("/home/me/.cache/voicemux/report.pdf"), text)
        for title in ["Open sessions", "Log", "System log (this launch)", "Reconnects"] {
            XCTAssertTrue(text.contains("== \(title) =="), "no \(title) section")
        }
    }

    func testTheSystemLogIsLeftOutWhenTheRingHasTheLines() {
        let text = VoiceMuxLogExport.text(
            header: header, date: date, sessions: [], ring: "a line\n", systemLogFallback: [], reconnectLog: ""
        )
        XCTAssertFalse(text.contains("== System log"), text)
    }

    /// The ring's lines, a known event included, go in; with MetricKit payloads, the export is a zip of both.
    @MainActor func testTheExportHoldsTheRingAndZipsMetricKitPayloads() throws {
        let store = VoiceMuxLogStore(directory: directory)
        let logger = VoiceMuxLogger(store: store, subsystem: "voicemux.tests")
        logger.log(.info, .app, "launch", ["version": "1.4"])
        let metricKit = VoiceMuxMetricKitSubscriber(directory: directory)

        let plain = try VoiceMuxLogExport.make(sessions: ["Build Host: main"], store: store, metricKit: metricKit, date: date)
        XCTAssertEqual(plain.url.pathExtension, "txt")
        let text = try String(contentsOf: plain.url, encoding: .utf8)
        XCTAssertTrue(text.contains(" info app launch version=1.4"), text)
        XCTAssertTrue(text.contains("Build Host: main"), text)
        XCTAssertEqual(plain.summary, "VoiceMux logs; launch")

        metricKit.save(Data(#"{"crashDiagnostics":[]}"#.utf8), received: date)
        let zipped = try VoiceMuxLogExport.make(sessions: [], store: store, metricKit: metricKit, date: date)
        XCTAssertEqual(zipped.url.pathExtension, "zip")
        let size = try XCTUnwrap(try zipped.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertGreaterThan(size, 0)
    }

    func testClearingRemovesTheRingAndThePayloads() {
        let store = VoiceMuxLogStore(directory: directory)
        VoiceMuxLogger(store: store, subsystem: "voicemux.tests").log(.info, .app, "launch", [:])
        let metricKit = VoiceMuxMetricKitSubscriber(directory: directory)
        metricKit.save(Data("{}".utf8), received: date)
        store.flush()

        VoiceMuxLogExport.clear(store: store, metricKit: metricKit)

        XCTAssertEqual(store.files(), [])
        XCTAssertEqual(metricKit.files(), [])
    }
}
