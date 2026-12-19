import Foundation
import XCTest

/// The simulator launch helpers every VoiceMux UI test shares.
class VoiceMuxUITestCase: XCTestCase {
    var app: XCUIApplication!

    /// Whether the test starts the app without XCUITest's idle wait and the last test's terminate (`XCUIFastStart`).
    class var startsFast: Bool { true }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        XCUIFastStart.install()
        XCUIFastStart.isEnabled = Self.startsFast
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        if let app { XCUIFastStart.kill(app) }
        try super.tearDownWithError()
    }

    /// The environment that seeds the saved server and session the UI tests open.
    static let seededServerEnvironment = [
        "VOICEMUX_UI_TESTING": "1",
        "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
        "VOICEMUX_DEBUG_SERVER_NAME": "UI Test Server",
        "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
        "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
        "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
        "VOICEMUX_DEBUG_TMUX_SESSION": "ui-test",
    ]

    /// Taps through the simulator's first-run swipe-typing card. The first keyboard a fresh simulator shows is the
    /// card in the keyboard's frame: it swallows keys and touches, and the app's tree has no keyboard for a check
    /// to find.
    func continuePastKeyboardTutorial() {
        // The keyboard's own Continue, not the setup wizard's.
        let continueButton = app.buttons.matching(
            NSPredicate(format: "label == 'Continue' AND NOT (identifier BEGINSWITH 'setup.')")
        ).firstMatch
        if continueButton.waitToExist(timeout: 1) { continueButton.tap() }
    }

    func launchSimulatorApp() {
        app.launchEnvironment["VOICEMUX_UI_TESTING"] = "1"
        app.launch()
    }

    /// Opens the seeded server's session. Without `attachesTmux`, the
    /// simulated server never answers tmux, so the terminal stays connecting.
    /// Home through the navigation menu: its Home button, at the top right of every level.
    func goHomeThroughMenu(file: StaticString = #filePath, line: UInt = #line) {
        // Each open session keeps its terminal screen, and while one opens the button's accessibility frame can
        // span the whole top row: touch the trailing end of the row, where the button is drawn.
        let button = app.buttons.matching(identifier: "terminal.navigation").firstMatch
        XCTAssertTrue(button.waitToExist(timeout: 5), "no navigation button", file: file, line: line)
        let frame = button.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.maxX - frame.height / 2, dy: frame.midY))
            .tap()
        let home = app.buttons["terminal.navigation.home"]
        XCTAssertTrue(home.waitToExist(timeout: 3), "no Home button", file: file, line: line)
        home.tap()
    }

    /// Opens the navigation menu on the session's windows, through the location title's window part: the navigation
    /// button opens History.
    func openWindowsMenu(file: StaticString = #filePath, line: UInt = #line) {
        let part = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(part.waitToExist(timeout: 5), "no window part in the title", file: file, line: line)
        part.tap()
    }

    func launchSeededSimulatorTerminal(attachesTmux: Bool = true, sessionName: String? = nil) {
        if attachesTmux {
            app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        }
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        if let sessionName {
            app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = sessionName
        }
        app.launch()

        // 15 s, not 5: an M4 swapping hard has taken over 5 s to open the terminal (train112, 113), and a quick
        // open returns as soon as it shows.
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 15), "the library never showed its resume row")
        session.tap()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 15), "the terminal never opened")
        if attachesTmux {
            waitForLiveTerminalInputReady(timeout: 10)
        }
    }

    func waitForLiveTerminalInputReady(timeout: TimeInterval) {
        let started = Date()
        let deadline = started.addingTimeInterval(timeout)
        let inputReady = app.descendants(matching: .any)["terminal.input.ready"]
        let statusReady = app.staticTexts["terminal.status.ready"]
        let failedStatuses = app.staticTexts.matching(identifier: "terminal.status.failed")

        while Date() < deadline {
            if inputReady.exists {
                return
            }

            if failedStatuses.firstMatch.exists {
                let messages = failedStatuses.allElementsBoundByIndex
                    .map { $0.label }
                    .filter { !$0.isEmpty }
                XCTFail(
                    messages.isEmpty
                        ? "Live SSH terminal failed before input became ready."
                        : messages.joined(separator: " / ")
                )
                return
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        let statusContext = statusReady.exists ? "terminal.status.ready existed" : "terminal.status.ready missing"
        // Diagnostic only: the resume-not-ready flake (2 in about 30k runs, 2026-12-15 and 16) left no sign of
        // whether input became ready late or never. Keep watching 30 s more, keep a screenshot and the app's last
        // log events, and still fail.
        let lateDeadline = Date().addingTimeInterval(30)
        var readyAfter: TimeInterval?
        while Date() < lateDeadline {
            if inputReady.exists {
                readyAfter = Date().timeIntervalSince(started)
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        attachInputReadinessDiagnostics()
        let outcome = readyAfter.map { String(format: "ready late, at %.1f s", $0) }
            ?? "never ready in \(Int(timeout) + 30) s"
        XCTFail("Timed out waiting for live SSH terminal input readiness (\(statusContext); \(outcome)).")
    }

    /// A screenshot and the app's last log events (`terminal.log.events`), kept with a failed readiness wait.
    private func attachInputReadinessDiagnostics() {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "input-not-ready"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let events = app.descendants(matching: .any)["terminal.log.events"]
        let text = events.exists ? (events.value as? String) ?? "" : "no terminal.log.events probe"
        let log = XCTAttachment(string: text)
        log.name = "input-not-ready-log-events"
        log.lifetime = .keepAlways
        add(log)
    }

    /// Drags the screen up by `fraction` of its height, from above the keyboard a form opens with, and without a fling:
    /// a swipe can carry a tall form far past a row near its top, under its header.
    func dragUp(by fraction: CGFloat = 0.25) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.55))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -fraction * app.frame.height)))
    }

    /// A press and downward drag of 60 pt from the centre of the composer's grabber.
    func dragComposerGrabber(prefix: String = "terminal.composer") {
        let grabber = app.descendants(matching: .any)["\(prefix).keyboard-dismiss"].firstMatch
        XCTAssertTrue(grabber.waitToExist(timeout: 3), "\(prefix) grabber missing")
        let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 60)))
    }

    /// Closes the terminal composer from its grabber: drags hide the software keyboard when it is up, the next
    /// closes. A tall composer first stops at half the screen (`GhosttyComposerHeightStops`), so a drag may only
    /// shorten it: up to three drags are given to hide the keyboard.
    func closeComposer() {
        if app.keyboards.firstMatch.exists {
            let gone = NSPredicate(format: "exists == false")
            var result = XCTWaiter.Result.timedOut
            for _ in 0..<3 where result != .completed {
                dragComposerGrabber()
                let expectation = XCTNSPredicateExpectation(predicate: gone, object: app.keyboards.firstMatch)
                result = XCTWaiter().wait(for: [expectation], timeout: 3)
            }
            XCTAssertEqual(result, .completed, "Three grabber drags did not hide the software keyboard.")
        }
        dragComposerGrabber()
    }

    var settingsForm: XCUIElement {
        let collectionView = app.collectionViews["settings.form"]
        if collectionView.exists {
            return collectionView
        }

        let table = app.tables["settings.form"]
        if table.exists {
            return table
        }

        return app.otherElements["settings.form"]
    }

    /// Drags Settings' form up (or, `back`, down, toward its top) until `reached` holds, and says whether it did.
    /// Each drag starts at the form's leading edge, beside its rows' toggles, sliders and steppers, and ends without a
    /// fling. It gives up after `maxDrags`, or once two drags in a row leave the form where it was: its end, or a busy
    /// simulator that took no gesture twice.
    @discardableResult
    func scrollSettings(back: Bool = false, maxDrags: Int = 30, until reached: () -> Bool) -> Bool {
        let (start, end): (CGFloat, CGFloat) = back ? (0.3, 0.8) : (0.8, 0.3)
        var unmoved = 0
        for _ in 0..<maxDrags {
            if reached() { return true }
            let form = settingsForm
            let before = settingsFormMark()
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: start))
                .press(forDuration: 0.05, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: end)))
            unmoved = settingsFormMark() == before ? unmoved + 1 : 0
            if unmoved == 2 { break }
        }
        return reached()
    }

    /// `isTappableInSettings`, and below Settings' navigation bar: scrolled back to the top rows, a drag can stop with
    /// a row under the bar, which takes the tap. (Dragging on past the top would pull Settings' sheet down.) The bar
    /// is checked first: asked of a row under it, isHittable throws ("Activation point invalid").
    func isClearOfSettingsBar(_ row: XCUIElement) -> Bool {
        guard row.exists else { return false }
        let bar = app.navigationBars["Settings"]
        if bar.exists, row.frame.minY < bar.frame.maxY { return false }
        return isTappableInSettings(row)
    }

    /// Whether a tap on Settings' `row` reaches it: whole on screen, clear of the home indicator. Hittable isn't
    /// enough: a row counts as hittable while its middle is still under the screen's bottom edge, where the tap
    /// lands and does nothing. The frame is checked first: asked of a row the form clips, isHittable throws.
    func isTappableInSettings(_ row: XCUIElement) -> Bool {
        guard row.exists else { return false }
        let frame = row.frame, window = app.windows.firstMatch.frame
        return frame.minY >= window.minY && frame.maxY <= window.maxY - 34 && row.isHittable
    }

    /// Scrolls Settings' form, down then back up, until `element` is wholly on screen, and says whether it is. Rows
    /// below the fold, or scrolled past, aren't made until they're near.
    @discardableResult
    func revealInSettings(_ element: XCUIElement) -> Bool {
        let shown = { element.exists && self.settingsForm.frame.contains(element.frame) }
        if shown() { return true }
        let above = element.exists && element.frame.minY < settingsForm.frame.minY
        return scrollSettings(back: above, until: shown) || scrollSettings(back: !above, until: shown)
    }

    /// Where Settings' first row is, and the first and last text the form holds, to tell whether a drag moved the
    /// form. The row alone can read the same after a drag that moved it: on iOS 18 a row has no identifier or
    /// label, and the next one can sit where it was.
    private func settingsFormMark() -> String {
        let row = settingsForm.cells.firstMatch
        guard row.exists else { return "" }
        let texts = settingsForm.staticTexts
        let count = texts.count
        let first = count > 0 ? texts.element(boundBy: 0).label : ""
        let last = count > 0 ? texts.element(boundBy: count - 1).label : ""
        return "\(row.identifier)|\(row.label)|\(Int(row.frame.minY))|\(first)|\(last)"
    }
}
