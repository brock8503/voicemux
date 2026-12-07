@testable import VoiceMux
import UIKit
import XCTest

final class FeedbackReportTests: XCTestCase {
    private let header = VoiceMuxLaunchHeader(
        appVersion: "1.0", build: "487600", ghosttyKit: "x", systemVersion: "iOS 26.1",
        deviceModel: "iPhone17,1", locale: "en_US", freeDiskBytes: nil
    )

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testPayloadLeavesLogsOutUnlessAttached() throws {
        var called = false
        let off = try FeedbackPayload.body(
            note: "n", screenshotPNG: nil, attachLogs: false, logs: { called = true; return "L" },
            header: header, deviceID: "D"
        )
        XCTAssertNil(try object(off)["logs"])
        XCTAssertFalse(called)
        let on = try FeedbackPayload.body(
            note: "n", screenshotPNG: nil, attachLogs: true, logs: { "the logs" }, header: header, deviceID: "D"
        )
        XCTAssertEqual(try object(on)["logs"] as? String, "the logs")
    }

    func testPayloadCarriesNoteHeaderDeviceAndScreenshot() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2])
        let json = try object(FeedbackPayload.body(
            note: "it broke", screenshotPNG: png, attachLogs: false, logs: { "" }, header: header, deviceID: "dev-1"
        ))
        XCTAssertEqual(json["note"] as? String, "it broke")
        XCTAssertEqual(json["deviceId"] as? String, "dev-1")
        XCTAssertEqual(json["appVersion"] as? String, "1.0")
        XCTAssertEqual(json["build"] as? String, "487600")
        XCTAssertEqual(json["device"] as? String, "iPhone17,1")
        XCTAssertEqual(json["system"] as? String, "iOS 26.1")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(json["screenshot"] as? String)), png)
        let bare = try object(FeedbackPayload.body(
            note: "x", screenshotPNG: nil, attachLogs: false, logs: { "" }, header: header, deviceID: "d"
        ))
        XCTAssertNil(bare["screenshot"])
    }

    func testAvailableInDebugAndTestFlightOnly() {
        let base = URL(fileURLWithPath: "/private/var/containers/Bundle/StoreKit")
        XCTAssertTrue(FeedbackReportAvailability.isAvailable(isDebugBuild: true, receiptURL: nil))
        XCTAssertTrue(FeedbackReportAvailability.isAvailable(
            isDebugBuild: false, receiptURL: base.appendingPathComponent("sandboxReceipt")))
        XCTAssertFalse(FeedbackReportAvailability.isAvailable(
            isDebugBuild: false, receiptURL: base.appendingPathComponent("receipt")))
        XCTAssertFalse(FeedbackReportAvailability.isAvailable(isDebugBuild: false, receiptURL: nil))
    }

    func testRelayConfigurationNeedsURLAndKey() {
        func make(_ url: String?, _ key: String?) -> FeedbackRelayConfiguration? {
            var info: [String: Any] = [:]
            if let url { info["VoiceMuxFeedbackRelayURL"] = url }
            if let key { info["VoiceMuxFeedbackRelayKey"] = key }
            return FeedbackRelayConfiguration.make(info: info, environment: [:])
        }
        XCTAssertNil(make(nil, nil))
        XCTAssertNil(make("https://r.example/x", nil))
        XCTAssertNil(make(nil, "k"))
        XCTAssertNil(make("", "k"))
        XCTAssertNil(make("https://r.example/x", "  "))
        XCTAssertNil(make("ftp://r.example/x", "k"))
        XCTAssertEqual(make(" https://r.example/x ", "k")?.url.absoluteString, "https://r.example/x")
        XCTAssertEqual(make("https://r.example/x", "k")?.key, "k")
    }

    // MARK: Client

    private final class StubProtocol: URLProtocol {
        nonisolated(unsafe) static var status = 201
        nonisolated(unsafe) static var headers: [String: String] = [:]
        nonisolated(unsafe) static var responseBody = Data()
        nonisolated(unsafe) static var seen: URLRequest?
        nonisolated(unsafe) static var seenBody: Data?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.seen = request
            if let stream = request.httpBodyStream {
                stream.open()
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    data.append(buffer, count: n)
                }
                stream.close()
                Self.seenBody = data
            } else {
                Self.seenBody = request.httpBody
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: Self.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.responseBody)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func client(status: Int, headers: [String: String] = [:], body: String = "") -> FeedbackRelayClient {
        StubProtocol.status = status
        StubProtocol.headers = headers
        StubProtocol.responseBody = Data(body.utf8)
        StubProtocol.seen = nil
        StubProtocol.seenBody = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return FeedbackRelayClient(
            configuration: FeedbackRelayConfiguration(url: URL(string: "https://r.example/report")!, key: "secret"),
            session: URLSession(configuration: config)
        )
    }

    func testClientDecodesReceiptAndSendsKeyAndBody() async throws {
        let c = client(status: 201, body: #"{"issue":"https://github.com/o/r/issues/7","number":7}"#)
        let receipt = try await c.send(Data("{}".utf8))
        XCTAssertEqual(receipt.number, 7)
        XCTAssertEqual(receipt.issue.absoluteString, "https://github.com/o/r/issues/7")
        XCTAssertEqual(StubProtocol.seen?.httpMethod, "POST")
        XCTAssertEqual(StubProtocol.seen?.value(forHTTPHeaderField: "X-Relay-Key"), "secret")
        XCTAssertEqual(StubProtocol.seen?.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(StubProtocol.seenBody, Data("{}".utf8))
        XCTAssertEqual(StubProtocol.seen?.timeoutInterval, 60)
    }

    private func assertSendFails(_ c: FeedbackRelayClient, _ expected: FeedbackRelayError) async {
        do {
            _ = try await c.send(Data("{}".utf8))
            XCTFail("expected \(expected)")
        } catch {
            XCTAssertEqual(error as? FeedbackRelayError, expected)
        }
    }

    func testClientMapsStatuses() async {
        await assertSendFails(client(status: 401), .unauthorized)
        await assertSendFails(client(status: 429, headers: ["Retry-After": "30"]), .rateLimited(retryAfter: 30))
        await assertSendFails(client(status: 500), .notConfigured)
        await assertSendFails(client(status: 400, body: #"{"error":"bad"}"#), .rejected(status: 400, message: "bad"))
        await assertSendFails(client(status: 201, body: "nope"), .invalidResponse)
    }

    func testLogTailKeepsTheNewestWholeLinesThatFit() {
        XCTAssertEqual(FeedbackLogTail.tail("short\nlog\n", maxBytes: 100), "short\nlog\n")
        let lines = (0..<1_000).map { "line \($0) caf\u{e9} \u{1F600}" }
        let text = lines.joined(separator: "\n") + "\n"
        let tail = FeedbackLogTail.tail(text, maxBytes: 5_000)
        XCTAssertLessThanOrEqual(tail.utf8.count, 5_000)
        XCTAssertGreaterThan(tail.utf8.count, 4_900)
        XCTAssertTrue(text.hasSuffix(tail))
        XCTAssertTrue(tail.hasPrefix("line "), String(tail.prefix(20)))
        XCTAssertTrue(tail.hasSuffix("line 999 caf\u{e9} \u{1F600}\n"))
        XCTAssertEqual(FeedbackLogTail.tail(String(repeating: "x", count: 50), maxBytes: 10), "")
        XCTAssertEqual(FeedbackLogTail.maxBytes, 1_500_000)
    }

    /// Shake opens the report in Debug, so iOS's shake to undo is off in the hosted app.
    @MainActor
    func testShakeToUndoIsOffWhenShakeOpensTheReport() {
        XCTAssertTrue(FeedbackReportAvailability.current)
        XCTAssertFalse(UIApplication.shared.applicationSupportsShakeToEdit)
    }
}

/// Shake to report opens on a second shake inside the window after the first, which only shows a hint.
final class FeedbackShakeGestureTests: XCTestCase {
    private var now: TimeInterval = 100

    private func gesture() -> FeedbackShakeGesture {
        FeedbackShakeGesture(now: { [unowned self] in self.now })
    }

    func testOneShakeShowsTheHintAndOpensNothing() {
        var shakes = gesture()
        XCTAssertEqual(shakes.shake(), .hint)
    }

    func testTwoShakesInsideTheWindowOpenTheReport() {
        var shakes = gesture()
        XCTAssertEqual(shakes.shake(), .hint)
        now += FeedbackShakeGesture.window - 0.1
        XCTAssertEqual(shakes.shake(), .open)
    }

    func testTwoShakesFurtherApartThanTheWindowStartANewWindow() {
        var shakes = gesture()
        XCTAssertEqual(shakes.shake(), .hint)
        now += FeedbackShakeGesture.window + 0.1
        XCTAssertEqual(shakes.shake(), .hint, "the late shake should start a new window")
        now += 0.5
        XCTAssertEqual(shakes.shake(), .open, "a shake inside the new window should open")
    }

    func testTheStateResetsAfterTheReportOpens() {
        var shakes = gesture()
        XCTAssertEqual(shakes.shake(), .hint)
        now += 0.5
        XCTAssertEqual(shakes.shake(), .open)
        now += 0.1
        XCTAssertEqual(shakes.shake(), .hint, "a shake right after opening should start over")
    }

    func testResetStartsOver() {
        var shakes = gesture()
        XCTAssertEqual(shakes.shake(), .hint)
        shakes.reset()
        now += 0.5
        XCTAssertEqual(shakes.shake(), .hint)
    }

    func testTheWindowIsAboutTwoSeconds() {
        XCTAssertEqual(FeedbackShakeGesture.window, 2)
    }
}

/// The shake hint's window must not pass for the keyboard's: the tracker takes the first window shown above `.alert`.
@MainActor
final class FeedbackShakeHintTests: XCTestCase {
    func testTheKeyboardWindowTrackerKeepsItsWindowThroughAHint() throws {
        let tracker = GhosttyKeyboardWindowTracker.shared
        try XCTSkipUnless(GhosttyKeyboardWindowTracker.isSupported, "no keyboard window tracking on this iOS")
        tracker.start()
        let appWindow = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first,
            "no app window"
        )
        let scene = try XCTUnwrap(appWindow.windowScene)
        // Stands in for the keyboard's window, which UIKit shows once, above the alert level.
        let keyboardWindow = UIWindow(windowScene: scene)
        keyboardWindow.windowLevel = .alert + 10
        keyboardWindow.isHidden = false
        defer { keyboardWindow.isHidden = true }
        XCTAssertTrue(tracker.window === keyboardWindow, "the tracker didn't take the stand-in keyboard window")

        let hint = FeedbackShakeHint()
        hint.show(over: appWindow, for: 60, onHide: {})
        let hintWindow = try XCTUnwrap(hint.window, "the hint showed no window")
        XCTAssertFalse(hintWindow.isHidden)
        XCTAssertLessThanOrEqual(hintWindow.windowLevel, .alert)
        XCTAssertGreaterThan(hintWindow.windowLevel, appWindow.windowLevel)
        XCTAssertFalse(hintWindow.isKeyWindow, "the hint took the key window")
        XCTAssertFalse(hintWindow.isUserInteractionEnabled, "the hint takes touches")
        XCTAssertTrue(tracker.window === keyboardWindow, "the hint passed for the keyboard's window")
        hint.hide()
        XCTAssertNil(hint.window)
        XCTAssertTrue(tracker.window === keyboardWindow, "the tracker lost the keyboard's window after the hint")
    }

    func testGoingToTheBackgroundTakesTheHintDown() throws {
        let appWindow = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first,
            "no app window"
        )
        // Its own center, so the app's other background observers don't run.
        let center = NotificationCenter()
        let hint = FeedbackShakeHint(notificationCenter: center)
        var hidden = 0
        hint.show(over: appWindow, for: 60, onHide: { hidden += 1 })
        XCTAssertNotNil(hint.window)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertNil(hint.window, "the hint stayed up in the background")
        XCTAssertEqual(hidden, 1, "going to the background didn't start the shakes over")
    }
}
