import Foundation
import Network
import XCTest

/// A shake opens Report a Problem over the screen, and Send posts the report to the relay.
final class FeedbackReportUITests: VoiceMuxUITestCase {
    private static let shakeNotification = "io.github.brock8503.voicemux.debug.shake"

    @MainActor
    func testAShakeOpensTheReportAndSendPostsIt() throws {
        let relay = try FeedbackRelayStub()
        defer { relay.stop() }
        app.launchEnvironment = [
            "VOICEMUX_UI_TESTING": "1",
            "VOICEMUX_UI_TESTING_FEEDBACK_RELAY_URL": "http://127.0.0.1:\(relay.port)/report",
            "VOICEMUX_UI_TESTING_FEEDBACK_RELAY_KEY": "test-key",
        ]
        app.launch()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 10), "Home never showed")

        shake()

        XCTAssertTrue(app.descendants(matching: .any)["feedback.sheet"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["feedback.screenshot"].firstMatch.exists, "no screenshot")
        let logs = app.switches["feedback.logs"]
        XCTAssertTrue(logs.exists, "no Attach logs toggle")
        XCTAssertEqual(logs.value as? String, "0", "Attach logs is on")
        let build = try XCTUnwrap(Bundle(for: Self.self).infoDictionary?["CFBundleVersion"] as? String)
        let info = app.descendants(matching: .any)["feedback.info"].firstMatch
        XCTAssertTrue(info.label.contains("(\(build))"), info.label)

        // A second shake while the report is up opens no second one.
        shake()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "feedback.sheet").count, 1)

        let note = "The prompt froze after a rotation."
        let noteField = app.textViews["feedback.note"]
        XCTAssertTrue(noteField.waitForExistence(timeout: 3))
        noteField.tap()
        noteField.typeText(note)
        XCTAssertTrue(app.descendants(matching: .any)["feedback.screenshot"].firstMatch.isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "feedback-sheet"
        attachment.lifetime = .keepAlways
        add(attachment)

        // The rest of the sheet, keyboard down and Attach logs on, then logs off again for Send.
        let form = app.descendants(matching: .any)["feedback.sheet"].firstMatch
        let markUp = app.buttons["feedback.screenshot.markup"]
        let remove = app.buttons["feedback.screenshot.remove"]
        // Drags without a fling (the simulator doesn't scroll on one), at the form's leading edge, beside the rows.
        for _ in 0..<4 where app.keyboards.firstMatch.exists || !info.isHittable {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.55))
                .press(forDuration: 0.05, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.15)))
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the keyboard stayed up")
        logs.switches.firstMatch.tap()
        XCTAssertTrue(logs.waitForValue("1", timeout: 3), "Attach logs didn't turn on")
        for element in [markUp, remove, logs, info] {
            XCTAssertTrue(element.isHittable, "\(element.identifier) is off screen")
        }
        Thread.sleep(forTimeInterval: 0.6)
        let full = XCTAttachment(screenshot: app.screenshot())
        full.name = "feedback-sheet-full"
        full.lifetime = .keepAlways
        add(full)
        logs.switches.firstMatch.tap()
        XCTAssertTrue(logs.waitForValue("0", timeout: 3), "Attach logs didn't turn off")

        app.buttons["feedback.send"].tap()

        XCTAssertEqual(XCTWaiter().wait(for: [relay.received], timeout: 15), .completed, "the relay got no report")
        let request = try XCTUnwrap(relay.request)
        XCTAssertEqual(request.headers["x-relay-key"], "test-key")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        XCTAssertEqual(json["note"] as? String, note)
        let screenshot = try XCTUnwrap(json["screenshot"] as? String)
        XCTAssertNotNil(Data(base64Encoded: screenshot).flatMap { $0.isEmpty ? nil : $0 }, "empty screenshot")
        XCTAssertNil(json["logs"], "logs sent with Attach logs off")

        XCTAssertTrue(app.descendants(matching: .any)["feedback.sent"].firstMatch.waitForExistence(timeout: 5))
    }

    /// A shake over another sheet opens the report on top of it, and Cancel goes back to that sheet.
    @MainActor
    func testAShakeOverSettingsOpensTheReportOnTop() {
        app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1"]
        app.launch()
        let settingsButton = app.buttons["library.settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10), "Home never showed")
        settingsButton.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5), "Settings never opened")

        shake()

        let sheet = app.descendants(matching: .any)["feedback.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "no report over Settings")
        app.buttons["feedback.cancel"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "Cancel didn't close the report")
        XCTAssertTrue(settingsForm.exists, "Settings closed with the report")
    }

    /// Stands in for shaking the phone: the app's DEBUG hook takes this as a shake on its key window.
    @MainActor
    private func shake() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.shakeNotification as CFString),
            nil, nil, true
        )
    }
}

/// The relay on 127.0.0.1 in the test runner: it answers one POST with an issue, and keeps what it was sent.
private final class FeedbackRelayStub: @unchecked Sendable {
    struct Request {
        let headers: [String: String]
        let body: Data
    }

    static let response = #"{"issue":"https://github.com/brock8503/voicemux-feedback/issues/7","number":7}"#

    let received = XCTestExpectation(description: "the relay got a report")
    private(set) var port: UInt16 = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "feedback.relay.stub")
    private let lock = NSLock()
    private var stored: Request?

    var request: Request? {
        lock.withLock { stored }
    }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = try XCTUnwrap(listener.port?.rawValue, "the relay stub has no port")
    }

    func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                self.lock.withLock { self.stored = request }
                self.answer(connection)
                self.received.fulfill()
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    /// The request once all of it is in: its headers, lowercased, and a body as long as Content-Length says.
    private static func parse(_ buffer: Data) -> Request? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        var headers: [String: String] = [:]
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        let body = buffer[end.upperBound...]
        guard body.count >= length else { return nil }
        return Request(headers: headers, body: Data(body.prefix(length)))
    }

    private func answer(_ connection: NWConnection) {
        let body = Data(Self.response.utf8)
        let head = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
