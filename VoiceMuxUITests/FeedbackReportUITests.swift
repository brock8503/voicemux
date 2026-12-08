import Foundation
import Network
import XCTest

/// Two shakes open Report a Problem over the screen (the first only hints), and Send posts the report to the relay.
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

        shakeToReport()

        XCTAssertTrue(app.descendants(matching: .any)["feedback.sheet"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["feedback.screenshot"].firstMatch.exists, "no screenshot")
        let publicNote = app.descendants(matching: .any)["feedback.public"].firstMatch
        XCTAssertTrue(publicNote.exists, "the sheet doesn't say reports are public")
        XCTAssertTrue(publicNote.label.contains("publicly on GitHub"), publicNote.label)
        let logs = app.switches["feedback.logs"]
        XCTAssertTrue(logs.exists, "no Attach logs toggle")
        XCTAssertEqual(logs.value as? String, "0", "Attach logs is on")
        let build = try XCTUnwrap(Bundle(for: Self.self).infoDictionary?["CFBundleVersion"] as? String)
        let info = app.descendants(matching: .any)["feedback.info"].firstMatch
        XCTAssertTrue(info.label.contains("(\(build))"), info.label)

        // Shaking twice more while the report is up opens no second one, and hints nothing.
        shake()
        Thread.sleep(forTimeInterval: 0.5)
        shake()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "feedback.sheet").count, 1)
        XCTAssertFalse(shakeHint.exists, "a shake over the report showed the hint")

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

        shakeToReport()

        let sheet = app.descendants(matching: .any)["feedback.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "no report over Settings")
        app.buttons["feedback.cancel"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "Cancel didn't close the report")
        XCTAssertTrue(settingsForm.exists, "Settings closed with the report")
    }

    /// The report opens with Attach logs in reach, and Cancel asks before throwing a typed note away.
    @MainActor
    func testTheReportShowsAttachLogsOnOpenAndAsksBeforeDiscardingANote() {
        app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1"]
        app.launch()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 10), "Home never showed")

        shakeToReport()

        let sheet = app.descendants(matching: .any)["feedback.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "no report")
        let logs = app.switches["feedback.logs"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3), "no Attach logs toggle")
        let screenshot = app.descendants(matching: .any)["feedback.screenshot"].firstMatch
        let thumbnailHeight = screenshot.frame.height
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(logs.frame), "Attach logs is off screen on open: \(logs.frame) in \(window)")
        XCTAssertTrue(logs.isHittable, "Attach logs can't be hit on open")
        // The row's centre is its label; the switch itself sits at the trailing edge.
        logs.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(logs.value as? String, "1", "tapping Attach logs didn't turn it on")

        let note = app.textViews["feedback.note"]
        XCTAssertTrue(note.exists)
        note.tap()
        note.typeText("zz")
        XCTAssertEqual(screenshot.frame.height, thumbnailHeight, accuracy: 1, "the thumbnail resized with the keyboard")
        app.buttons["feedback.cancel"].tap()
        let keep = app.buttons["Keep Editing"]
        XCTAssertTrue(keep.waitForExistence(timeout: 3), "Cancel with a note didn't ask first")
        XCTAssertTrue(app.buttons["Discard"].exists, "no Discard button")
        keep.tap()
        XCTAssertTrue(sheet.exists, "Keep Editing closed the report")
        XCTAssertEqual(note.value as? String, "zz", "Keep Editing lost the note")

        app.buttons["feedback.cancel"].tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3), "no Discard on the second Cancel")
        discard.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "Discard didn't close the report")
    }

    /// At the largest text size the title wraps or shrinks between Cancel and Share rather than being cut off.
    @MainActor
    func testTheReportTitleFitsAtTheLargestTextSize() {
        app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1"]
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 10), "Home never showed")

        shakeToReport()

        let cancel = app.buttons["feedback.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "no report")
        let navigation = app.navigationBars["Report a Problem"]
        let title = navigation.staticTexts["Report a Problem"].firstMatch
        XCTAssertTrue(title.exists, "no title")
        XCTAssertGreaterThanOrEqual(title.frame.minX, cancel.frame.maxX, "the title runs under Cancel")
        // Not cut off: it wraps (two lines, taller than the bar's buttons), or it scales to fill the gap whole.
        let share = app.buttons["feedback.share"]
        XCTAssertLessThanOrEqual(title.frame.maxX, share.frame.minX, "the title runs under Share")
        let gap = share.frame.minX - cancel.frame.maxX
        let wrapped = title.frame.height > 1.25 * cancel.frame.height
        let scaledWhole = title.frame.width >= 0.9 * gap
        XCTAssertTrue(wrapped || scaledWhole, "the title is cut off: \(title.frame) in a gap of \(gap)")
    }

    /// A shake over a terminal snapshots the terminal's Metal-drawn rows too: its part of the report's thumbnail
    /// isn't one flat colour.
    @MainActor
    func testAShakeOverATerminalCapturesTheTerminal() throws {
        let relay = try FeedbackRelayStub()
        defer { relay.stop() }
        app.launchEnvironment = [
            "VOICEMUX_UI_TESTING_FEEDBACK_RELAY_URL": "http://127.0.0.1:\(relay.port)/report",
            "VOICEMUX_UI_TESTING_FEEDBACK_RELAY_KEY": "test-key",
            // A pane of long numbered lines, so text fills the screen.
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}",
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "80",
            "VOICEMUX_UI_TEST_TMUX_LINE_WIDTH": "160",
        ]
        launchSeededSimulatorTerminal()
        if app.keyboards.firstMatch.exists {
            app.buttons["terminal.keyboard"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed up")
        }
        let rows = app.descendants(matching: .any)["terminal.pane.rows"].firstMatch
        XCTAssertTrue(rows.waitForExistence(timeout: 10), "no pane rows probe")
        let printed = NSPredicate { _, _ in (rows.value as? String)?.contains("pane 0 line") == true }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: printed, object: nil)], timeout: 10),
            .completed, "the terminal never showed its lines"
        )
        Thread.sleep(forTimeInterval: 1)

        let window = app.windows.firstMatch.frame
        let terminal = terminalRegion()
        // The live screen shows the lines, so a flat thumbnail below is the capture's doing.
        let screen = try XCTUnwrap(
            ScreenshotPixels(XCUIScreen.main.screenshot().image, region: terminal), "can't read the screen"
        )
        XCTAssertGreaterThan(screen.contentShare(), 0.005, "the terminal on screen is one colour")

        shakeToReport()

        XCTAssertTrue(app.descendants(matching: .any)["feedback.sheet"].firstMatch.waitForExistence(timeout: 5))
        let thumbnail = app.descendants(matching: .any)["feedback.screenshot"].firstMatch
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 3), "no screenshot")
        Thread.sleep(forTimeInterval: 1)
        // The thumbnail is the window scaled to fit and centred in the element's frame.
        let frame = thumbnail.frame
        let scale = min(frame.width / window.width, frame.height / window.height)
        let origin = CGPoint(
            x: (frame.width - window.width * scale) / 2,
            y: (frame.height - window.height * scale) / 2
        )
        let mapped = CGRect(
            x: origin.x + (terminal.minX - window.minX) * scale,
            y: origin.y + (terminal.minY - window.minY) * scale,
            width: terminal.width * scale,
            height: terminal.height * scale
        ).insetBy(dx: 2, dy: 2)
        let captured = try XCTUnwrap(
            ScreenshotPixels(thumbnail.screenshot().image, region: mapped), "can't read the thumbnail"
        )
        let attachment = XCTAttachment(image: captured.image, quality: .original)
        attachment.name = "feedback-terminal-capture"
        attachment.lifetime = .keepAlways
        add(attachment)
        let share = captured.contentShare()
        XCTAssertGreaterThan(
            share, 0.005,
            "the terminal's part of the screenshot is one colour: \(share) of \(captured.width)x\(captured.height) differ"
        )
    }

    /// A shake with the composer focused puts the keyboard away; typing then goes to the note, not the composer
    /// behind the sheet, and no Undo Typing alert shows.
    @MainActor
    func testAShakeFromTheComposerPutsTheKeyboardAway() throws {
        let relay = try FeedbackRelayStub()
        defer { relay.stop() }
        app.launchEnvironment = [
            "VOICEMUX_UI_TESTING_FEEDBACK_RELAY_URL": "http://127.0.0.1:\(relay.port)/report",
            "VOICEMUX_UI_TESTING_FEEDBACK_RELAY_KEY": "test-key",
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}",
        ]
        launchSeededSimulatorTerminal()
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        let composer = app.textViews["terminal.composer.field"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "the composer didn't open")
        composer.tap()
        composer.typeText("echo draft")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "no keyboard before the shake")

        shakeToReport()

        XCTAssertTrue(app.descendants(matching: .any)["feedback.sheet"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the keyboard stayed up")
        XCTAssertFalse(app.alerts.firstMatch.exists, "an alert shows over the report")

        let note = app.textViews["feedback.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 3))
        note.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the note didn't take the keyboard")
        note.typeText("zz")
        XCTAssertEqual(note.value as? String, "zz", "the typing didn't go to the note")
        app.buttons["feedback.cancel"].tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 3), "Cancel with a note didn't ask first")
        discard.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["feedback.sheet"].firstMatch.waitForNonExistence(timeout: 5),
            "Cancel didn't close the report"
        )
        XCTAssertEqual(composer.value as? String, "echo draft", "the composer's draft changed")

        // Input comes back once the report is closed.
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the composer got no keyboard back")
        composer.typeText("!")
        // The tap puts the caret where it landed, so the "!" can be anywhere in the draft.
        XCTAssertEqual(
            (composer.value as? String)?.replacingOccurrences(of: "!", with: ""), "echo draft",
            "typing didn't reach the composer"
        )
        XCTAssertEqual((composer.value as? String)?.count, "echo draft!".count, "the '!' didn't land once")
    }

    /// The part of the screen only the terminal's rows draw on: the terminal screen below the navigation bar and
    /// above the toolbar.
    @MainActor
    private func terminalRegion() -> CGRect {
        var region = app.otherElements["terminal.screen"].firstMatch.frame.intersection(app.windows.firstMatch.frame)
        let navigation = app.buttons.matching(identifier: "terminal.navigation").firstMatch
        if navigation.exists, navigation.frame.maxY > region.minY {
            region = CGRect(
                x: region.minX, y: navigation.frame.maxY,
                width: region.width, height: region.maxY - navigation.frame.maxY
            )
        }
        let toolbar = app.buttons["terminal.toolbar-key.0"]
        if toolbar.exists, toolbar.frame.minY < region.maxY {
            region.size.height = toolbar.frame.minY - region.minY
        }
        return region
    }

    /// One shake over a terminal with the keyboard up shows a hint and opens nothing; the keyboard stays, and the
    /// hint goes once the window for a second shake has passed.
    @MainActor
    func testASingleShakeShowsTheHintAndOpensNothing() {
        app.launchEnvironment = ["VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}"]
        launchSeededSimulatorTerminal()
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        let composer = app.textViews["terminal.composer.field"]
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "the composer didn't open")
        composer.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard before the shake")

        shake()

        XCTAssertTrue(shakeHint.waitForExistence(timeout: 2), "no hint after one shake")
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "feedback-shake-hint"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertEqual(shakeHint.label, "Shake again to report a problem")
        let sheet = app.descendants(matching: .any)["feedback.sheet"].firstMatch
        XCTAssertFalse(sheet.exists, "one shake opened the report")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the hint put the keyboard away")
        XCTAssertTrue(shakeHint.waitForNonExistence(timeout: 5), "the hint stayed up")
        XCTAssertFalse(sheet.exists, "the report opened after the hint")
    }

    private var shakeHint: XCUIElement {
        app.descendants(matching: .any)["feedback.shakeHint"].firstMatch
    }

    /// Shakes twice, as the app wants for a report: the second, half a second after the first, opens it. No wait
    /// for the hint between them, so a slow query can't push the second shake out of the window.
    @MainActor
    private func shakeToReport() {
        shake()
        Thread.sleep(forTimeInterval: 0.5)
        shake()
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
