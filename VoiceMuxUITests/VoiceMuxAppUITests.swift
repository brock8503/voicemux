import Darwin
import Foundation
import ObjectiveC
import UIKit
import XCTest

final class VoiceMuxAppUITests: VoiceMuxUITestCase {
    /// The connection fields of the harness's live SSH configuration. The app
    /// reads the credential from the same file itself.
    private struct LiveSSHConfiguration: Decodable {
        var displayName: String?
        let host: String
        var port: String?
        let username: String
        var sessionName: String?
        var tmuxExecutablePath: String?
    }

    private struct LiveSSHCleanupHarnessError: Error, CustomStringConvertible {
        let description: String
    }

    private var acceptedExpectedLiveHostKey = false
    private var startedLiveSession = false
    private var launchedLiveSSHApp = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        installSystemPromptMonitor()
        try waitForEarlierLiveTestCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The cleanup harness removes a live test's tmux sessions as soon as
        // the test ends. An app left running would reattach and recreate them.
        if launchedLiveSSHApp {
            app.terminate()
        }
        super.tearDown()
    }

    /// See `LiveSSHHarness.waitForEarlierCleanupThenMarkThisTest`.
    private func waitForEarlierLiveTestCleanupThenMarkThisTest() throws {
        do {
            try liveHarness.waitForEarlierCleanupThenMarkThisTest()
        } catch let error as LiveSSHHarness.Error {
            throw LiveSSHCleanupHarnessError(description: error.description)
        }
    }

    private var liveHarness: LiveSSHHarness { LiveSSHHarness(testName: name) }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSettingsUsableAtAccessibilityTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        launchSimulatorApp()
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 2))
        XCTAssertTrue(app.switches["settings.use-default-font"].isHittable)
    }

    /// At the largest text size the theme is a menu, the app's own like Typeface's, read as its title and the
    /// theme in use, and it still changes the theme.
    func testThemeIsAMenuAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchSimulatorApp()
        app.buttons["library.settings"].firstMatch.tap()
        let theme = app.buttons["settings.theme"]
        // Clear of the screen's bottom edge, where a tap on a half-shown row doesn't reach it.
        let bottom = app.windows.firstMatch.frame.maxY - 80
        scrollSettings { theme.isHittable && theme.frame.maxY < bottom }
        XCTAssertTrue(theme.waitForExistence(timeout: 3))
        XCTAssertTrue(theme.label.hasPrefix("Terminal theme, "), "read as \(theme.label)")
        theme.tap()
        let latte = app.buttons["Latte"]
        XCTAssertTrue(latte.waitForExistence(timeout: 2), "the menu didn't open")
        latte.tap()
        XCTAssertTrue(waitForLabel(theme, "Terminal theme, Latte"))
    }

    /// From the first accessibility text size a menu's value goes under its title, across the row, rather than into
    /// half of it, where "JetBrains Mono (default)" broke mid-word.
    func testTypefaceValueGoesUnderItsTitleAtAccessibilityTextSizes() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        launchSimulatorApp()
        app.buttons["library.settings"].firstMatch.tap()
        let typeface = app.buttons["settings.typeface"]
        scrollSettings { typeface.isHittable }
        XCTAssertTrue(typeface.waitForExistence(timeout: 3))
        // Under its title it starts at the row's leading edge; beside it, it started past the middle.
        XCTAssertLessThan(
            typeface.frame.minX, app.windows.firstMatch.frame.width * 0.25,
            "the value is beside its title: \(typeface.frame)"
        )
        XCTAssertEqual(typeface.label, "Typeface, JetBrains Mono (default)")
    }

    /// The typeface menu reads as the picker it replaced: its title, then the face in use.
    func testTypefaceMenuNamesTheFaceInUse() {
        launchSimulatorApp()
        app.buttons["library.settings"].firstMatch.tap()
        let typeface = app.buttons["settings.typeface"]
        XCTAssertTrue(typeface.waitForExistence(timeout: 3))
        XCTAssertEqual(typeface.label, "Typeface, JetBrains Mono (default)")
        typeface.tap()
        XCTAssertTrue(app.buttons["JetBrains Mono (default)"].waitForExistence(timeout: 2), "the menu didn't open")
    }

    /// At the largest text size the terminal's location title still fits the capsule it's drawn in, which
    /// keeps the navigation button's height.
    func testTerminalTitleStaysInItsCapsuleAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title.session"]
        let navigation = app.buttons["terminal.navigation"]
        XCTAssertTrue(app.buttons["terminal.navigation.title.pane"].waitForExistence(timeout: 10))
        XCTAssertTrue(title.exists)
        XCTAssertGreaterThanOrEqual(title.frame.minY, navigation.frame.minY - 1, "the title rose out of its capsule")
        XCTAssertLessThanOrEqual(title.frame.maxY, navigation.frame.maxY + 1, "the title spilled out of its capsule")
    }

    func testCreatesSSHServerThenStartsFirstSessionWithSimulatorTransport() {
        launchSimulatorApp()
        openConnectionSetup()
        fillConnectionForm()

        saveServerAndStartSession()
        _ = waitForTerminalHomeButton()
    }

    /// VoiceOver names each server field by its caption, since the caption is a separate text above it.
    func testServerFormFieldsAreNamedForVoiceOver() {
        launchSimulatorApp()
        openConnectionSetup()
        XCTAssertTrue(app.textFields["connection.name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["connection.name"].label, "Name")
        XCTAssertEqual(app.textFields["connection.host"].label, "IP or Hostname")
        XCTAssertEqual(app.textFields["connection.port"].label, "Port")
        XCTAssertEqual(app.textFields["connection.username"].label, "User")
        XCTAssertEqual(app.secureTextFields["connection.password"].label, "Password")
    }

    /// A new server form opens ready to type in its first field, with no tap first.
    func testNewServerFormFocusesName() {
        launchSimulatorApp()
        openConnectionSetup()
        let name = app.textFields["connection.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForKeyboardFocus(name), "New Server opened without Name focused")
    }

    /// At the largest text size the sign-in method is a menu, since its three segments clip, and choosing from it
    /// switches the form's sign-in rows.
    func testServerFormMethodIsAMenuAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchSimulatorApp()
        openConnectionSetup()
        let method = app.buttons["connection.authentication.method"]
        for _ in 0..<4 where !method.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(method.waitForExistence(timeout: 3))
        XCTAssertEqual(method.label, "Method, Password")
        method.tap()
        let privateKey = app.buttons["Private Key"]
        XCTAssertTrue(privateKey.waitForExistence(timeout: 2), "the menu didn't open")
        privateKey.tap()
        XCTAssertTrue(waitForLabel(method, "Method, Private Key"))
        // The key rows follow the method; at this size they start below the fold, where a Form makes no rows.
        let importKey = app.buttons["connection.private-key.import"]
        for _ in 0..<4 where !importKey.exists {
            app.swipeUp()
        }
        XCTAssertTrue(importKey.waitForExistence(timeout: 2), "choosing Private Key didn't show its rows")
    }

    /// At the largest text size a recent session's time moves under its name, beside the server's, so the name
    /// isn't broken a few letters a line beside a trailing time.
    func testRecentSessionTimeMovesUnderTheNameAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_NAME": "devbox",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
                "VOICEMUX_DEBUG_TMUX_SESSION": "workbench",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()

        let row = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let subtitle = row.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "devbox, Opened")).firstMatch
        XCTAssertTrue(subtitle.exists, "the time isn't under the name: \(row.debugDescription)")
        XCTAssertTrue(row.staticTexts["workbench"].exists)
        XCTAssertFalse(row.staticTexts["just now"].exists, "the time still trails the row")
    }

    /// A new session form opens ready to type its name.
    func testNewSessionFormFocusesItsName() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()
        openFirstServerDetail()
        let newSession = app.buttons["library.server.new-session.toolbar"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 5))
        newSession.tap()
        let session = app.textFields["connection.session"]
        XCTAssertTrue(session.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForKeyboardFocus(session), "New Session opened without its name focused")
    }

    private func waitForKeyboardFocus(_ element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 3) == .completed
    }

    /// While Add is disabled, the form says what it still needs, and the line goes once it has it all.
    func testServerFormSaysWhatItStillNeeds() {
        launchSimulatorApp()
        openConnectionSetup()
        let footer = app.staticTexts["connection.server.footer"]
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        XCTAssertEqual(footer.label, "Enter a name, a host, a user and a password.")
        XCTAssertEqual(app.textFields["connection.host"].placeholderValue, "Required")

        app.textFields["connection.name"].tap()
        app.textFields["connection.name"].typeText("Example Server")
        app.textFields["connection.host"].tap()
        app.textFields["connection.host"].typeText("127.0.0.1")
        XCTAssertTrue(waitForLabel(footer, "Enter a user and a password."))

        tapFormField(app.textFields["connection.username"])
        typeTextThenReturn("demo", into: app.textFields["connection.username"])
        let password = app.secureTextFields["connection.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 2))
        password.typeText("demo-password")
        XCTAssertTrue(footer.waitForNonExistence(timeout: 3), "the line stayed once the form could be added")
    }

    private func waitForLabel(_ element: XCUIElement, _ label: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 3) == .completed
    }

    /// The server form closes when pulled down, as an iOS sheet does, and the setup ends with it, so Add Server
    /// opens it again. Once something has been typed, the pull asks first, and keeping on editing keeps the typing.
    func testServerFormClosesOnPullAndAsksBeforeDiscardingTyping() {
        launchSimulatorApp()
        let name = app.textFields["connection.name"]

        openConnectionSetup()
        pullFormDown()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "Pulling down the empty form didn't close it.")

        openConnectionSetup()
        name.tap()
        name.typeText("Draft server")
        pullFormDown()
        // An alert: an action sheet at the X traps in UIKit as it closes with the keyboard up.
        let discard = app.buttons["connection.discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Pulling down the typed-in form didn't ask first.")
        XCTAssertTrue(app.staticTexts["Discard Changes?"].exists, "The dialog's title is missing.")
        XCTAssertTrue(app.staticTexts["The new server won't be saved."].exists, "The dialog's message is missing.")
        app.buttons["connection.keep-editing"].firstMatch.tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5), "Keep Editing didn't close the question.")
        XCTAssertEqual(name.value as? String, "Draft server", "Keeping on editing lost the typing.")

        pullFormDown()
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "The second pull didn't ask either.")
        discard.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "Discard didn't close the form.")
        XCTAssertTrue(app.buttons["library.empty.add-server"].waitForExistence(timeout: 5))
    }

    /// An untouched Edit Server form holds the saved password; a pull closes it without asking, and without iOS
    /// offering to save that password.
    func testUntouchedEditServerFormClosesOnPullWithoutPasswordSaveOffer() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()
        openFirstServerDetail()
        let edit = app.buttons["library.server.edit"]
        let name = app.textFields["connection.name"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))

        pullFormDown()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "Pulling down the untouched form didn't close it.")
        XCTAssertFalse(app.buttons["connection.discard"].firstMatch.exists, "The untouched form asked to discard.")
        assertNoPasswordSaveOffer(after: "pulling Edit Server down")
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5), "Edit Server didn't open again after the pull.")
    }

    /// Tapping the X again right after keeping on editing asks again, once iOS has closed the first question, rather
    /// than being lost while that question is still closing. A person taps sooner than XCUITest's own waits allow, so
    /// the two taps run without them.
    func testXRightAfterKeepingEditingAsksAgain() throws {
        // From iOS 26 the question grows from the X, which stays tappable while it closes. Before, it's an action
        // sheet whose dimmed backdrop covers the X until it has closed, so a tap that soon never reaches the app.
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
        ) else {
            throw XCTSkip("Before iOS 26 the closing action sheet covers the X, so the quick tap never reaches the app.")
        }
        launchSimulatorApp()
        let name = app.textFields["connection.name"]
        openConnectionSetup()
        name.tap()
        name.typeText("Draft server")
        let x = app.buttons["connection.cancel"]
        x.tap()
        let discard = app.buttons["connection.discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "The X didn't ask.")

        let outside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let xAgain = x.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        try withoutWaitingForTheAppToSettle {
            outside.tap()
            xAgain.tap()
        }
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "The X tapped right after keeping on editing was lost.")
        XCTAssertEqual(name.value as? String, "Draft server", "Keeping on editing lost the typing.")
    }

    /// A session form holds only a name, so a pull or the X closes it without asking, even once typed in; the
    /// server forms ask first.
    func testSessionFormClosesWithoutAskingEvenTypedIn() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()
        openFirstServerDetail()
        let newSession = app.buttons["library.server.new-session.toolbar"]
        let name = app.textFields["connection.session"]
        let discard = app.buttons["connection.discard"].firstMatch

        XCTAssertTrue(newSession.waitForExistence(timeout: 5))
        newSession.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("draft")
        pullSheetDown(titled: "New Session")
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "Pulling down the typed-in session form didn't close it.")
        XCTAssertFalse(discard.exists, "The session form asked before discarding.")

        XCTAssertTrue(newSession.waitForExistence(timeout: 5))
        newSession.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("draft")
        app.buttons["connection.cancel"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "The X didn't close the typed-in session form.")
        XCTAssertFalse(discard.exists, "The session form asked before discarding.")
    }

    /// Edit Session closes the same way: a pull or the X, without asking, with its name changed.
    func testEditSessionFormClosesWithoutAskingWhenChanged() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()
        let session = app.descendants(matching: .any)
            .matching(identifier: "library.session.resume")
            .firstMatch
        let name = app.textFields["connection.session"]
        let discard = app.buttons["connection.discard"].firstMatch

        for closesWithX in [false, true] {
            XCTAssertTrue(session.waitForExistence(timeout: 5))
            session.swipeLeft()
            let edit = app.buttons["Edit"]
            XCTAssertTrue(edit.waitForExistence(timeout: 2), "The session row offered no Edit.")
            edit.tap()
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            name.tap()
            name.typeText("-renamed")
            if closesWithX {
                app.buttons["connection.cancel"].tap()
            } else {
                pullSheetDown(titled: "Edit Session")
            }
            XCTAssertTrue(name.waitForNonExistence(timeout: 5), "Edit Session didn't close.")
            XCTAssertFalse(discard.exists, "Edit Session asked before discarding.")
        }
    }

    /// Pulls a sheet down from its navigation bar, wherever its height puts the bar.
    private func pullSheetDown(titled title: String) {
        let bar = app.navigationBars[title]
        XCTAssertTrue(bar.waitForExistence(timeout: 2), "No \(title) sheet to pull down.")
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
            withVelocity: XCUIGestureVelocity(900),
            thenHoldForDuration: 0
        )
    }

    /// Runs `taps` with XCUITest's wait for the app to settle before each event switched off, so they land as soon
    /// after each other as a person's would, then switches it back on. The wait is an XCTest internal; without it the
    /// test can't tap quickly enough, so it skips.
    private func withoutWaitingForTheAppToSettle(_ taps: () -> Void) throws {
        guard let process = NSClassFromString("XCUIApplicationProcess"),
              let wait = class_getInstanceMethod(
                  process,
                  NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")
              )
        else {
            throw XCTSkip("This Xcode's XCUITest has no settle wait to switch off.")
        }
        let returnAtOnce: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        let original = method_setImplementation(wait, imp_implementationWithBlock(returnAtOnce))
        defer { method_setImplementation(wait, original) }
        taps()
    }

    /// Pulls the open sheet down from its top, quickly, as a thumb flicks it away.
    private func pullFormDown() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
            withVelocity: XCUIGestureVelocity(900),
            thenHoldForDuration: 0
        )
    }

    /// iOS offers to save a typed password when the form holding it closes.
    /// VoiceMux keeps server passwords in its own Keychain, so the server form
    /// closes without that offer.
    func testServerFormClosesWithoutPasswordSaveOffer() {
        launchSimulatorApp()
        openConnectionSetup()
        fillConnectionForm()
        app.buttons["connection.cancel"].tap()
        let discard = app.buttons["connection.discard"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Closing a filled form didn't ask before discarding it.")
        discard.tap()
        XCTAssertTrue(app.buttons["library.empty.add-server"].waitForExistence(timeout: 5))
        assertNoPasswordSaveOffer(after: "Cancel")

        openConnectionSetup()
        fillConnectionForm()
        app.buttons["connection.save"].tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["library.server.detail"].waitForExistence(timeout: 5)
        )
        assertNoPasswordSaveOffer(after: "Save")
    }

    /// Return on the last field shown saves the server. The tmux path is
    /// hidden in the collapsed Advanced group, so Return skips it.
    func testReturnOnPasswordSavesServer() {
        launchSimulatorApp()
        openConnectionSetup()
        fillConnectionForm()
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == true"),
            object: app.buttons["connection.save"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)

        app.secureTextFields["connection.password"].typeText("\n")

        XCTAssertTrue(
            app.descendants(matching: .any)["library.server.detail"].waitForExistence(timeout: 5),
            "Return on the password should save the server."
        )
    }

    /// Advanced, a control and not a field, takes the keyboard down as it opens, and its path comes into view rather
    /// than opening under the keyboard. The port takes only digits and the host no spaces.
    func testAdvancedOpensClearOfTheKeyboard() {
        launchSimulatorApp()
        openConnectionSetup()
        let name = app.textFields["connection.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForKeyboardFocus(name), "New Server opened without the keyboard")

        let host = app.textFields["connection.host"]
        tapFormField(host)
        host.typeText("bad host")
        XCTAssertTrue(host.waitForValue("badhost", timeout: 3), "the host took a space: \(String(describing: host.value))")
        let port = app.textFields["connection.port"]
        tapFormField(port)
        port.typeText("22x")
        XCTAssertTrue(port.waitForValue("22", timeout: 3), "the port took a letter: \(String(describing: port.value))")

        // Above the keyboard, where it can be tapped.
        let advanced = app.buttons["Advanced"]
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        for _ in 0..<6 where !advanced.exists || advanced.frame.maxY > keyboardTop - 8 {
            app.swipeUp()
        }
        advanced.tap()
        XCTAssertTrue(advanced.waitForValue("Expanded", timeout: 2), "Advanced didn't open")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the keyboard stayed up over Advanced")
        let executable = app.textFields["connection.tmux-executable"]
        XCTAssertTrue(executable.waitForExistence(timeout: 2))
        let inView = NSPredicate { _, _ in executable.isHittable && executable.frame.maxY <= self.app.windows.firstMatch.frame.maxY }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: inView, object: nil)], timeout: 3), .completed,
            "Advanced's path isn't in view: \(executable.frame)"
        )
    }

    /// Save stays disabled while the tmux path is invalid, so the path's
    /// problem shows as it is typed and Advanced can't be collapsed over it.
    func testInvalidTmuxPathKeepsAdvancedOpen() {
        launchSimulatorApp()
        openConnectionSetup()
        fillConnectionForm()

        let advanced = app.buttons["Advanced"]
        for _ in 0..<4 where !advanced.isHittable {
            app.swipeUp()
        }
        advanced.tap()
        let executable = app.textFields["connection.tmux-executable"]
        XCTAssertTrue(executable.waitForExistence(timeout: 2))
        tapFormField(executable)
        typeTextAndConfirm("~/bin/tmux", into: executable)
        let problem = app.staticTexts["Enter an absolute path beginning with /."]
        XCTAssertTrue(problem.waitForExistence(timeout: 2), "The path's problem should show as it is typed.")
        XCTAssertFalse(app.buttons["connection.save"].isEnabled)

        advanced.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(executable.exists, "Advanced should stay open while the path is invalid.")
        XCTAssertTrue(problem.exists)

        // Correcting the path keeps Advanced open, also while the field is briefly empty. The field's
        // clear button empties it back to Automatic.
        tapFormField(executable)
        let clear = app.buttons["connection.tmux-executable.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 2), "A filled, focused path should offer its clear button.")
        clear.tap()
        let emptied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '' OR value == 'Automatic'"),
            object: executable
        )
        XCTAssertEqual(XCTWaiter.wait(for: [emptied], timeout: 2), .completed, "Clear should empty the path.")
        XCTAssertFalse(clear.exists, "An empty path has nothing to clear.")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(executable.exists, "Advanced closed while the path was being corrected.")
        typeTextAndConfirm("/usr/local/bin/tmux", into: executable)
        XCTAssertFalse(problem.exists)
        XCTAssertTrue(app.buttons["connection.save"].isEnabled)
    }

    /// Terminals stay alive behind Home. Home draws its colors from the default terminal theme (dark by
    /// default), not from the system appearance, so it stays dark under a light system.
    func testHomeFollowsTheDefaultThemeNotTheSystemAppearance() {
        XCUIDevice.shared.appearance = .light
        launchSeededSimulatorTerminal()
        XCTAssertLessThan(
            averageLuminance(app.screenshot()) ?? 1,
            0.5,
            "The terminal should show its default dark theme."
        )

        openHomeFromTerminal()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        XCTAssertLessThan(
            averageLuminance(app.screenshot()) ?? 1,
            0.5,
            "Home should follow the default dark theme, not the light system appearance."
        )
    }

    /// The bar buttons (Home's, a server's, New Server's), icons and text alike, are the theme's accent on iOS 18,
    /// never the system's blue. On iOS 26 they are the glass bar's own ink, white in a dark theme and near black in a
    /// light one, with no accent fill (the user's call of 2026-12-08), and no tint the app sets recolours them:
    /// 1c192855's tint for the fields' caret turned them Dracula's purple.
    func testBarButtonsKeepTheBarsInkInEveryTheme() throws {
        // Each theme's accent, `paletteHex(4)`: Dracula's purple and Latte's blue.
        let themes: [(name: String, isLight: Bool, accent: [Int])] = [
            ("dracula", false, [0xBD, 0x93, 0xF9]),
            ("voicemuxLight", true, [0x1E, 0x66, 0xF5]),
        ]
        for theme in themes {
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme.name
            app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
            launchSimulatorApp()
            for id in ["library.settings", "library.add-server"] {
                try assertBarInk(app.buttons[id].firstMatch, theme: theme)
            }
            let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
            XCTAssertTrue(server.waitForExistence(timeout: 5))
            server.tap()
            for id in ["library.server.edit", "library.server.new-session.toolbar"] {
                try assertBarInk(app.buttons[id].firstMatch, theme: theme)
            }
            app.navigationBars.buttons.firstMatch.tap()
            let add = app.buttons["library.add-server"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            try assertBarInk(app.buttons["connection.cancel"].firstMatch, theme: theme)
            fillConnectionForm()
            let save = app.buttons["connection.save"].firstMatch
            XCTAssertTrue(save.isEnabled, "Add isn't enabled on a filled form")
            try assertBarInk(save, theme: theme)
            app.terminate()
        }
    }

    /// `button`'s glyph is the glass bar's ink on iOS 26 and `theme`'s accent before it.
    private func assertBarInk(
        _ button: XCUIElement,
        theme: (name: String, isLight: Bool, accent: [Int]),
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let id = button.identifier
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(id)", file: file, line: line)
        // The bar's buttons settle a moment after they appear: glass, then the glyph.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let shot = button.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(theme.name)-\(id)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let pixels = try XCTUnwrap(ScreenshotPixels(shot.image, region: CGRect(origin: .zero, size: shot.image.size)))
        let ink = try XCTUnwrap(pixels.ink(), "\(id) has no ink in \(theme.name)", file: file, line: line)
        if #available(iOS 26.0, *) {
            // Dracula's purple is 102 apart from channel to channel, Latte's blue 215; the bar's ink a few at most.
            XCTAssertLessThan(ink.max()! - ink.min()!, 40, "\(id) is tinted \(ink) in \(theme.name)", file: file, line: line)
            if theme.isLight {
                XCTAssertLessThan(ink.max()!, 100, "\(id) isn't dark ink in \(theme.name): \(ink)", file: file, line: line)
            } else {
                XCTAssertGreaterThan(ink.min()!, 200, "\(id) isn't white in \(theme.name): \(ink)", file: file, line: line)
            }
        } else {
            // The system's blue is (0, 136, 255) in the dark: far from Dracula's purple, too near Latte's blue to tell.
            let apart = zip(ink, theme.accent).map { abs($0 - $1) }.max()!
            XCTAssertLessThan(apart, 40, "\(id) is \(ink), not the accent, in \(theme.name)", file: file, line: line)
        }
    }

    /// A field's caret is the theme's accent, not the system's blue (0, 136, 255): Dracula's purple and Mocha's blue
    /// (Latte's blue is too near the system's to tell apart in a screenshot).
    func testAFieldsCaretIsTheThemesAccent() throws {
        for theme in [("dracula", [0xBD, 0x93, 0xF9]), ("voicemuxDark", [0x89, 0xB4, 0xFA])] {
            app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme.0
            launchSimulatorApp()
            openConnectionSetup()
            let name = app.textFields["connection.name"]
            name.tap()
            name.typeText("x")
            // The caret blinks: look for it in shots a tenth of a second apart, over two blinks.
            var caret: [Int]?
            var last: XCUIScreenshot?
            for _ in 0..<24 where caret == nil {
                let shot = app.screenshot()
                last = shot
                caret = ScreenshotPixels(shot.image, region: name.frame)?.ink(near: theme.1)
                if caret == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            }
            if let last {
                let attachment = XCTAttachment(screenshot: last)
                attachment.name = "\(theme.0)-caret"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            XCTAssertNotNil(caret, "no caret in \(theme.0)'s accent in the Name field")
            app.terminate()
        }
    }

    func testToolbarKeysUpdateRetainedSimulatorTerminalAndFirstSlotOpensShortcuts() {
        launchSeededSimulatorTerminal()

        XCTAssertEqual(app.buttons["terminal.toolbar-key.0"].label, "Control")
        openHomeFromTerminal()
        XCTAssertEqual(app.buttons["library.settings"].label, "Settings")
        app.buttons["library.settings"].tap()
        let toolbarKeys = app.buttons["settings.toolbar-keys"]
        if !toolbarKeys.waitForExistence(timeout: 1) {
            scrollSettings { toolbarKeys.exists }
        }
        toolbarKeys.tap()
        app.buttons["settings.toolbar-keys.slot.0"].tap()
        selectToolbarKey("Page Down")
        app.buttons["settings.toolbar-keys.slot.1"].tap()
        selectToolbarKey("Control")
        app.buttons["settings.toolbar-keys.slot.2"].tap()
        selectToolbarKey("Home")
        app.navigationBars["Toolbar & Composer"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()

        let retainedSession = app.buttons["library.active-session.show"].firstMatch
        XCTAssertTrue(retainedSession.waitForExistence(timeout: 5))
        retainedSession.tap()

        let first = app.buttons["terminal.toolbar-key.0"]
        let control = app.buttons["terminal.toolbar-key.1"]
        let third = app.buttons["terminal.toolbar-key.2"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertEqual(first.label, "Page Down")
        XCTAssertEqual(control.label, "Control")
        XCTAssertEqual(third.label, "Home")

        attachScreenshot(named: "toolbar-keys-control-moved")

        waitForLiveTerminalInputReady(timeout: 10)
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 2))
        attachScreenshot(named: "toolbar-keys-first-slot-shortcuts")
        app.otherElements["terminal.screen"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            .tap()
        XCTAssertFalse(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 1))
    }

    /// Dictation keeps the screen from locking with Keep Screen On off, and stopping it lets the screen sleep
    /// again, so a long dictation isn't cut off by the lock.
    func testDictationHoldsTheScreenOnUntilItStops() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = "Run the focused tests"
        launchSeededSimulatorTerminal(attachesTmux: false)
        let awake = app.descendants(matching: .any)["screen.awake"]
        XCTAssertTrue(awake.waitForExistence(timeout: 5))
        XCTAssertTrue(awake.waitForValue("off", timeout: 3), "the screen is held on before dictating")

        app.buttons["terminal.composer.toggle"].tap()
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()
        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertTrue(awake.waitForValue("on", timeout: 3), "dictation let the screen lock")

        stop.tap()
        XCTAssertTrue(awake.waitForValue("off", timeout: 5), "the screen stayed held on after dictation stopped")
    }

    /// The composer underlines a misspelling but not shell words. Tapping the word brings a row of
    /// replacements onto the keyboard, between the composer and the keys; picking one puts it in place of the
    /// word and takes the row away. The row is never wider than the screen, has no Ignore, and scrolls when
    /// more than three replacements are offered.
    func testComposerUnderlinesAMisspellingAndOffersReplacements() {
        launchSeededSimulatorTerminal(attachesTmux: false)
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("please refacter, teh grep kubectl rg ")

        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForExistence(timeout: 3))
        XCTAssertTrue(flagged.waitForValue("refacter teh", timeout: 3), "underlined \(flagged.value ?? "")")
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        XCTAssertFalse(firstGuess.exists, "the row showed before a word was tapped")

        tapCharacter(11, in: field)
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3), "tapping the word offered nothing")
        let key = app.keyboards.keys.element(boundBy: 0)
        XCTAssertGreaterThanOrEqual(firstGuess.frame.minY, field.frame.maxY, "the row isn't below the composer")
        XCTAssertLessThanOrEqual(firstGuess.frame.maxY, key.frame.minY, "the row isn't above the keys")
        XCTAssertFalse(app.buttons["Ignore"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ignore'")).firstMatch.exists)
        let bar = app.descendants(matching: .any)["terminal.composer.spelling"].firstMatch
        if bar.exists { XCTAssertLessThanOrEqual(bar.frame.width, app.frame.width, "the row is wider than the screen") }

        // The checker's order can differ between devices; the right word is among the choices.
        let guess = app.buttons.matching(NSPredicate(format: "label == %@", "Replace with refactor")).firstMatch
        XCTAssertTrue(guess.exists, "refactor wasn't offered")
        guess.tap()
        XCTAssertTrue(field.waitForValue("please refactor, teh grep kubectl rg ", timeout: 3))
        XCTAssertTrue(flagged.waitForValue("teh", timeout: 3), "still underlined \(flagged.value ?? "")")
        XCTAssertTrue(firstGuess.waitForNonExistence(timeout: 3), "the row stayed up after a pick")

        // "teh" has more replacements than fit: the fourth sits at the edge until the row is swiped. The caret is
        // moved to the end first: the pick left it three characters from "teh", where a press held a little long
        // (a synthesized tap on a busy machine) starts UIKit's caret drag, which, cancelled by the tap, puts the
        // caret back and opens the edit menu.
        tapCharacter(40, in: field)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        tapCharacter(18, in: field)
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3))
        let fourth = app.buttons["terminal.composer.spelling.guess.3"]
        XCTAssertTrue(fourth.exists, "fewer than four replacements for teh")
        XCTAssertGreaterThan(fourth.frame.maxX, app.frame.maxX, "the fourth replacement fit without scrolling")
        firstGuess.swipeLeft()
        XCTAssertLessThanOrEqual(fourth.frame.maxX, app.frame.maxX + 1, "the row didn't scroll")

        // Typing closes the row without a pick.
        field.typeText("x")
        XCTAssertTrue(firstGuess.waitForNonExistence(timeout: 3), "typing left the row up")
    }

    /// Taps the middle of character `index` of the composer's single, monospaced line: about 46 characters
    /// across the field at the default font size.
    func tapCharacter(_ index: Int, in field: XCUIElement) {
        let characterWidth = field.frame.width / 46
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 4 + characterWidth * (CGFloat(index) + 0.5), dy: 0)).tap()
    }

    func testComposerDictationStopAndCancelFlow() {
        let transcript = "Review the current changes and run the focused tests"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = transcript
        launchSeededSimulatorTerminal(attachesTmux: false)

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "composer opened without keyboard"))
        let composer = app.otherElements["terminal.composer.bounds"]
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        let editingComposerFrame = composer.frame
        let editingTerminalFrame = app.otherElements["terminal.screen"].frame
        guard let editingContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertGreaterThan(
            editingComposerFrame.height,
            60,
            "The editor and controls must use distinct rows even for an empty draft."
        )
        XCTAssertGreaterThan(
            editingComposerFrame.width,
            app.otherElements["terminal.screen"].frame.width * 0.9,
            "The composer must use the full bottom-chrome width."
        )
        let placeholder = app.staticTexts["terminal.composer.placeholder"]
        XCTAssertTrue(placeholder.exists)

        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()

        let cancel = app.buttons["terminal.composer.dictation.cancel"]
        let stop = app.buttons["terminal.composer.dictation.stop"]
        let meter = app.descendants(matching: .any)["terminal.composer.dictation.meter"]
        let keyboardDismiss = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertTrue(meter.waitForExistence(timeout: 3))
        XCTAssertFalse(placeholder.exists)
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "dictation started with keyboard hidden"))
        XCTAssertFalse(keyboardDismiss.exists)
        attachScreenshot(named: "composer-dictation-recording")
        XCTAssertLessThan(
            composer.frame.height,
            editingComposerFrame.height,
            "Active dictation must collapse the same composer surface into a compact row."
        )
        XCTAssertEqual(
            composer.frame.width,
            editingComposerFrame.width,
            accuracy: 1,
            "Dictation must not shrink the composer."
        )
        XCTAssertEqual(
            app.otherElements["terminal.screen"].frame,
            editingTerminalFrame,
            "Transient dictation must not resize the terminal surface."
        )
        guard let recordingContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertEqual(recordingContinuity.effectiveViewport, editingContinuity.effectiveViewport)
        XCTAssertEqual(recordingContinuity.bottomChrome, editingContinuity.bottomChrome)

        stop.tap()

        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, transcript)
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "dictation stopped with keyboard hidden"))
        attachScreenshot(named: "composer-dictation-result")

        field.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "composer field focused"))
        let visibleKeyboardFrame = app.keyboards.firstMatch.frame
        field.typeText(" Keep this draft")
        guard let originalDraft = field.value as? String else {
            XCTFail("Composer field did not expose its edited draft")
            return
        }
        mic.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        XCTAssertFalse(placeholder.exists)
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "dictation kept keyboard visible"))
        XCTAssertEqual(app.keyboards.firstMatch.frame, visibleKeyboardFrame)
        XCTAssertFalse(keyboardDismiss.exists, "Transient dictation states must not show the keyboard drag affordance.")
        attachScreenshot(named: "composer-dictation-recording-keyboard-visible")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        cancel.tap()

        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, originalDraft)
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "dictation cancelled with keyboard visible"))
        XCTAssertEqual(app.keyboards.firstMatch.frame, visibleKeyboardFrame)
        XCTAssertTrue(keyboardDismiss.waitForExistence(timeout: 3))
        attachScreenshot(named: "composer-dictation-cancelled")

        mic.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "second dictation kept keyboard visible"))
        XCTAssertEqual(app.keyboards.firstMatch.frame, visibleKeyboardFrame)
        XCTAssertFalse(keyboardDismiss.exists)
        stop.tap()

        XCTAssertTrue(field.waitForExistence(timeout: 3))
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "dictation stopped with keyboard visible"))
        XCTAssertEqual(app.keyboards.firstMatch.frame, visibleKeyboardFrame)
        XCTAssertTrue(keyboardDismiss.waitForExistence(timeout: 3))

        closeComposer()
        XCTAssertFalse(
            composer.waitForExistence(timeout: 1),
            "Close must dismiss the composer when terminal keyboard handoff is unavailable."
        )
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "composer close fallback"))
    }

    func testComposerGrabberHidesKeyboardThenCloses() {
        launchSeededSimulatorTerminal(attachesTmux: true)

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 10))
        composerToggle.tap()
        let placeholder = app.descendants(matching: .any)["terminal.composer.placeholder"].firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5))
        placeholder.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "composer keyboard before grabber drag"))

        dragComposerGrabber()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "first grabber drag hides keyboard", timeout: 5))
        let composer = app.otherElements["terminal.composer.bounds"]
        XCTAssertTrue(composer.exists, "The first drag must leave the composer open.")

        dragComposerGrabber()
        XCTAssertTrue(composer.waitForNonExistence(timeout: 5), "The second drag must close the composer.")
        XCTAssertTrue(app.descendants(matching: .any)["terminal.toolbar-key.0"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Close composer")).firstMatch.exists,
            "The chevron close button must be gone."
        )
    }

    func testComposerDictationKeepsFullChromeWidth() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = "Width stability"
        launchSeededSimulatorTerminal(attachesTmux: false)

        let terminal = app.otherElements["terminal.screen"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        // Exercise the allocated button cell outside the inscribed circular
        // feedback. The full cell must remain interactive even though only
        // the circle is rendered when the control is pressed. The cell runs
        // the group's full height, so its outer top corner lies on the
        // group's rounded end, past the glass that takes touches; its inner
        // top corner, beside the keyboard button, is under the group's
        // straight top edge.
        composerToggle
            .coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0))
            .withOffset(CGVector(dx: -2, dy: 2))
            .tap()

        let composer = app.otherElements["terminal.composer.bounds"]
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertFalse(keyboardToggle.exists, "Composer mode must not expose a keyboard button.")
        let composerWidth = composer.frame.width
        XCTAssertGreaterThan(
            composerWidth,
            terminal.frame.width * 0.9,
            "The composer must use the full bottom-chrome width."
        )

        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()

        let cancel = app.buttons["terminal.composer.dictation.cancel"]
        let meter = app.descendants(matching: .any)["terminal.composer.dictation.meter"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        XCTAssertTrue(meter.waitForExistence(timeout: 3))
        XCTAssertEqual(
            composer.frame.width,
            composerWidth,
            accuracy: 1,
            "Dictation must not shrink the composer."
        )
        attachScreenshot(named: "composer-dictation-width-stable")

        cancel.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        XCTAssertEqual(composer.frame.width, composerWidth, accuracy: 1)
    }

    func testComposerDictationCanRestartAfterNoSpeech() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_NO_SPEECH"] = "1"
        launchSeededSimulatorTerminal(attachesTmux: false)

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()

        let mic = app.buttons["terminal.composer.mic"]
        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))

        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("Can you check my Gmail?")
        attachScreenshot(named: "composer-compact-polished")

        mic.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        stop.tap()

        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["No speech detected. Try again."].exists)

        mic.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["No speech detected. Try again."].exists)
    }

    /// On a tmux session the Tabs sheet covers the terminal, which gives up the keyboard under it and gets it
    /// back when the sheet closes. A responder left under a sheet has UIKit bring its keyboard back over the
    /// sheet for anything there that reloads input views, as a menu's list does.
    /// The navigation menu floats over the terminal's head, so the keyboard stays up under it and after it.
    func testTheNavigationMenuLeavesTheKeyboardUp() {
        launchSeededSimulatorTerminal()
        let terminal = app.otherElements["terminal.screen"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        terminal.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "terminal keyboard before the menu"))

        app.buttons["terminal.navigation"].tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.window.' AND identifier ENDSWITH '.connect'")).firstMatch.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "terminal keyboard after the menu"))
        XCTAssertTrue(waitForTerminalFirstResponder(true), "The terminal lost the keyboard to the menu.")
    }

    func testComposerClosesWithKeyboardDownAndRestoresViewport() {
        launchSeededSimulatorTerminal()

        let terminal = app.otherElements["terminal.screen"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))

        XCTAssertNotNil(waitForKeyboardPresence(false, label: "terminal keyboard hidden before composer toggle"))

        guard let hiddenContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let composerField = app.textViews["terminal.composer.field"]
        XCTAssertTrue(composerField.waitForExistence(timeout: 3))
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "composer opened with keyboard hidden"))
        guard let hiddenOpenContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        // The composer covers the terminal's foot rather than shrink it, so tmux's rows don't change.
        XCTAssertEqual(hiddenOpenContinuity.effectiveViewport, hiddenContinuity.effectiveViewport)
        XCTAssertNotEqual(hiddenOpenContinuity.bottomChrome, hiddenContinuity.bottomChrome)

        closeComposer()
        XCTAssertFalse(composerField.waitForExistence(timeout: 1))
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "composer closed with keyboard hidden"))
        guard let hiddenClosedContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertEqual(hiddenClosedContinuity.effectiveViewport, hiddenContinuity.effectiveViewport)

        terminal.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "terminal keyboard before composer toggle"))
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 3),
            "Composer continuity must be exercised with the software keyboard visibly on screen."
        )

        let keyboard = app.keyboards.firstMatch
        let initialKeyboardFrame = keyboard.frame
        guard let initialContinuity = waitForKeyboardContinuity(owner: "terminal") else {
            return
        }

        composerToggle.tap()
        XCTAssertTrue(composerField.waitForExistence(timeout: 3))
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "composer keyboard after terminal handoff"))
        guard let composerContinuity = waitForKeyboardContinuity(owner: "composer") else {
            return
        }
        XCTAssertEqual(composerContinuity.willHideCount, initialContinuity.willHideCount)
        XCTAssertEqual(keyboard.frame, initialKeyboardFrame)
        XCTAssertEqual(
            composerContinuity.effectiveViewport,
            initialContinuity.effectiveViewport,
            "Opening the composer must cover the terminal viewport, not resize it, "
                + "from live=\(initialContinuity.liveViewport), effective=\(initialContinuity.effectiveViewport) "
                + "to live=\(composerContinuity.liveViewport), effective=\(composerContinuity.effectiveViewport); "
                + "bottomChrome \(initialContinuity.bottomChrome) → \(composerContinuity.bottomChrome), "
                + "safeAreaBottom \(initialContinuity.safeAreaBottom) → \(composerContinuity.safeAreaBottom)."
        )
        composerField.typeText("Keep this draft")
        XCTAssertEqual(composerField.value as? String, "Keep this draft")
        attachScreenshot(named: "composer-toggle-dock-open")

        // The grabber hides the keyboard before it closes, so the composer closes with the keyboard down and
        // the terminal's viewport is as it was.
        closeComposer()
        XCTAssertFalse(composerField.waitForExistence(timeout: 1))
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard stays hidden after composer close", stableFor: 0.75))
        guard let closedContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertEqual(closedContinuity.effectiveViewport, hiddenContinuity.effectiveViewport)
        attachScreenshot(named: "composer-toggle-dock-closed")

        composerToggle.tap()
        XCTAssertTrue(composerField.waitForExistence(timeout: 3))
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "composer reopened with keyboard hidden"))
        guard let reopenedContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertEqual(composerField.value as? String, "Keep this draft")
        XCTAssertEqual(reopenedContinuity.effectiveViewport, hiddenOpenContinuity.effectiveViewport)

        closeComposer()
        XCTAssertFalse(composerField.waitForExistence(timeout: 1))
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard hidden after second composer close", stableFor: 0.75))
        guard let reclosedContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertEqual(reclosedContinuity.effectiveViewport, hiddenContinuity.effectiveViewport)
    }

    func testSwipeUpOnTheComposerBringsBackTheKeyboard() {
        launchSeededSimulatorTerminal()

        hideKeyboardIfPresent()
        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        if app.keyboards.firstMatch.exists { dragComposerGrabber() }
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down before the swipe", stableFor: 0.5))

        // On the text area.
        swipeUp(on: field)
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "keyboard after a swipe up on the field"))
        XCTAssertNotNil(waitForKeyboardContinuity(owner: "composer"))

        // With it up, another swipe up leaves it, and the composer, as they are.
        swipeUp(on: field)
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "keyboard after a second swipe up", stableFor: 0.75))
        XCTAssertTrue(field.exists)

        // On the grabber.
        dragComposerGrabber()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down before the grabber swipe", stableFor: 0.5))
        let grabber = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 3))
        swipeUp(on: grabber)
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "keyboard after a swipe up on the grabber"))
        XCTAssertTrue(field.exists, "a swipe up on the grabber closed the composer")
    }

    private func swipeUp(on element: XCUIElement) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -60)))
    }

    func testComposerHandleDismissesAndEditorRestoresKeyboard() {
        app.launchArguments += ["-terminal.composer.keyboardDismissHintShown", "NO"]
        launchSeededSimulatorTerminal()

        hideKeyboardIfPresent()
        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()

        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "composer keyboard before handle drag"))
        guard let visibleContinuity = waitForKeyboardContinuity(owner: "composer") else {
            return
        }

        let handle = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"]
        XCTAssertTrue(handle.waitForExistence(timeout: 3))
        attachScreenshot(named: "composer-keyboard-dismiss-hint")
        let dragStart = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let dragEnd = dragStart.withOffset(CGVector(dx: 0, dy: 14))
        dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)

        XCTAssertNotNil(waitForKeyboardPresence(false, label: "composer keyboard after handle drag"))
        XCTAssertTrue(field.exists, "Dismissing the keyboard must keep the composer open.")
        guard let hiddenContinuity = waitForKeyboardContinuity(owner: "none") else {
            return
        }
        XCTAssertGreaterThan(hiddenContinuity.willHideCount, visibleContinuity.willHideCount)
        attachScreenshot(named: "composer-keyboard-dismissed")

        field.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "composer keyboard after editor retap"))
        XCTAssertNotNil(waitForKeyboardContinuity(owner: "composer"))
        XCTAssertTrue(handle.waitForExistence(timeout: 3))
    }

    func testComposerMultilineKeepsWidthAndKeyboardStable() {
        launchSeededSimulatorTerminal()

        let terminal = app.otherElements["terminal.screen"]
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard hidden before composer send"))

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()

        let composerField = app.textViews["terminal.composer.field"]
        XCTAssertTrue(composerField.waitForExistence(timeout: 3))
        composerField.tap()
        XCTAssertNotNil(waitForKeyboardPresence(true, label: "composer keyboard before send"))
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 3),
            "Composer Send continuity must be exercised with the software keyboard visibly on screen."
        )
        let initialTextWidth = composerField.frame.width

        let initialText = "Explain why this composer keeps its width"
        composerField.typeText(initialText)
        XCTAssertEqual(composerField.value as? String, initialText)

        let composerBounds = app.otherElements["terminal.composer.bounds"]
        XCTAssertTrue(composerBounds.waitForExistence(timeout: 3))
        let composerWidthBeforeWrapping = composerBounds.frame.width
        XCTAssertGreaterThan(
            composerWidthBeforeWrapping,
            terminal.frame.width * 0.55,
            "The composer must fill the bottom chrome rather than shrink-wrap its content."
        )
        composerField.typeText(
            " and explain why the composer keeps the same width while its text wraps across multiple lines"
        )
        XCTAssertEqual(
            composerBounds.frame.width,
            composerWidthBeforeWrapping,
            accuracy: 1,
            "Multiline text must grow the composer upward without changing its width."
        )
        XCTAssertGreaterThan(
            composerField.frame.width,
            composerBounds.frame.width * 0.88,
            "The editor must use the composer width instead of sitting between controls."
        )
        XCTAssertEqual(
            composerField.frame.width,
            initialTextWidth,
            accuracy: 1,
            "The editor must keep its full width as text wraps."
        )

        let attachmentButton = app.buttons["terminal.composer.attachments"]
        let micButton = app.buttons["terminal.composer.mic"]
        let sendButton = app.buttons["terminal.composer.send"]
        XCTAssertEqual(attachmentButton.label, "Add attachment")
        XCTAssertLessThanOrEqual(composerField.frame.maxY, attachmentButton.frame.minY)
        XCTAssertEqual(attachmentButton.frame.midY, micButton.frame.midY, accuracy: 1)
        XCTAssertEqual(micButton.frame.midY, sendButton.frame.midY, accuracy: 1)
        XCTAssertLessThan(attachmentButton.frame.maxX, micButton.frame.minX)
        attachScreenshot(named: "composer-multiline-width-stable")

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 1))
        attachScreenshot(named: "composer-multiline-keyboard-stable")
    }

    /// A tall composer (two attachments, a draft of about ten lines) stands on the keyboard: its bottom on the
    /// keyboard's top, its send row in view, the draft scrolling inside it once it can grow no more.
    func testATallComposerStaysAboveTheKeyboard() {
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))
        field.typeText("several")
        pasteSolidPicture(.red, into: field)
        pasteSolidPicture(.blue, into: field)
        let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Preview Pasted image"))
        XCTAssertTrue(waitForCount(of: chips, toBe: 2, timeout: 10))
        field.typeText(String(repeating: " scroll anchor bugs when the composer is up", count: 8))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))
        attachScreenshot(named: "tall-composer-keyboard-up")
        assertComposerStands(on: app.keyboards.firstMatch.frame.minY, below: "the keyboard")
    }

    /// The spelling row rides on top of the keyboard, so a tall composer stands on the row: tapping a misspelled
    /// word lifts the whole composer by the row's height, its send row still in view.
    func testATallComposerStaysAboveTheSpellingRow() {
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))
        field.typeText("teh several")
        pasteSolidPicture(.red, into: field)
        pasteSolidPicture(.blue, into: field)
        let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Preview Pasted image"))
        XCTAssertTrue(waitForCount(of: chips, toBe: 2, timeout: 10))
        field.typeText(String(repeating: " scroll anchor bugs when the composer is up", count: 4))
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("teh", timeout: 3), "underlined \(flagged.value ?? "")")

        // The draft's first line, a few lines up: the middle of teh's second character.
        let characterWidth = field.frame.width / 46
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: 4 + characterWidth * 1.5, dy: 13)).tap()
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3), "tapping the word offered nothing")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let bar = app.descendants(matching: .any)["terminal.composer.spelling"].firstMatch
        XCTAssertTrue(bar.exists, "no spelling row")
        let rowTop = bar.frame.minY
        attachScreenshot(named: "tall-composer-spelling-row")
        assertComposerStands(on: rowTop, below: "the spelling row")

        // Typing closes the row, and the composer drops back onto the keyboard.
        field.typeText("x")
        XCTAssertTrue(firstGuess.waitForNonExistence(timeout: 3), "typing left the row up")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        assertComposerStands(on: app.keyboards.firstMatch.frame.minY, below: "the keyboard")
    }

    /// A draft of several lines, as a list is typed, with a picture: the spelling row comes in between the
    /// keyboard and the composer, which rises by the row's height, its send row clear of the row.
    func testAComposerOfSeveralLinesRisesOverTheSpellingRow() {
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))
        pasteSolidPicture(.red, into: field)
        let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Preview Pasted image"))
        XCTAssertTrue(waitForCount(of: chips, toBe: 1, timeout: 10))
        field.typeText("teh polish:\n1. show the setup in the history menu\n2. keep the row\n3. last")
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("teh", timeout: 3), "underlined \(flagged.value ?? "")")
        let composer = app.otherElements["terminal.composer.bounds"]
        let composerHeight = composer.frame.height
        XCTAssertGreaterThan(field.frame.height, 60, "the draft isn't several lines: \(field.frame)")

        let characterWidth = field.frame.width / 46
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: 4 + characterWidth * 1.5, dy: 13)).tap()
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3), "tapping the word offered nothing")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let bar = app.descendants(matching: .any)["terminal.composer.spelling"].firstMatch
        XCTAssertTrue(bar.exists, "no spelling row")
        attachScreenshot(named: "several-lines-spelling-row")
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        XCTAssertLessThanOrEqual(bar.frame.maxY, keyboardTop + 0.5, "the row is on the keys: \(bar.frame) \(keyboardTop)")
        XCTAssertEqual(composer.frame.height, composerHeight, accuracy: 1, "the composer changed height under the row")
        assertComposerStands(on: bar.frame.minY, below: "the spelling row")
    }

    /// Turned to landscape with the keyboard up, the toolbar stands on the keyboard: none of it is left where it
    /// was for portrait, under the keys.
    func testTheToolbarStaysAboveTheKeyboardAfterTurningToLandscape() {
        launchPortraitWithTheKeyboardUp()
        turnToLandscape()
        let keyboard = app.keyboards.firstMatch
        let toggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        attachScreenshot(named: "landscape-toolbar-keyboard-up")
        XCTAssertLessThanOrEqual(
            toggle.frame.maxY, keyboard.frame.minY + 0.5,
            "the toolbar is under the keyboard: toolbar=\(toggle.frame) keyboard=\(keyboard.frame) screen=\(app.frame)"
        )
        XCTAssertTrue(toggle.isHittable, "the toolbar can't be tapped: \(toggle.frame)")
    }

    /// An open composer turned to landscape with the keyboard up moves onto the keyboard's new top.
    func testAnOpenComposerStaysAboveTheKeyboardAfterTurningToLandscape() {
        launchPortraitWithTheKeyboardUp()
        let field = openComposerAndType("several scroll anchor bugs")
        XCTAssertTrue(field.exists)
        turnToLandscape()
        attachScreenshot(named: "landscape-composer-keyboard-up")
        assertComposerStands(
            on: app.keyboards.firstMatch.frame.minY, below: "the keyboard", checksTop: false,
            slack: Self.landscapeKeyboardInsetShortfall
        )
        XCTAssertTrue(app.buttons["terminal.composer.send"].isHittable, "send can't be tapped in landscape")
    }

    /// In landscape the spelling row rides on the keyboard there too, and the composer stands on the row.
    func testTheComposerStaysAboveTheSpellingRowInLandscape() {
        launchPortraitWithTheKeyboardUp()
        let field = openComposerAndType("teh several")
        turnToLandscape()
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("teh", timeout: 3), "underlined \(flagged.value ?? "")")
        // The field is twice as wide in landscape, so its characters are counted at the portrait width's size.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: 4 + Self.composerCharacterWidth * 1.5, dy: 13)).tap()
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3), "tapping the word offered nothing")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let bar = app.descendants(matching: .any)["terminal.composer.spelling"].firstMatch
        XCTAssertTrue(bar.exists, "no spelling row")
        attachScreenshot(named: "landscape-composer-spelling-row")
        // On its side the composer is as high as it goes with the keyboard up, so the row stands slimmer for its
        // send row to clear it (#8).
        assertComposerStands(
            on: bar.frame.minY, below: "the spelling row", checksTop: false,
            slack: Self.landscapeKeyboardInsetShortfall
        )
        // And on it, not above: made here, the row took its slim height only after iOS measured it for the keyboard's
        // inset, which left the composer 17 pt above it.
        let bounds = app.otherElements["terminal.composer.bounds"]
        XCTAssertEqual(
            bounds.frame.maxY, bar.frame.minY, accuracy: Self.landscapeKeyboardInsetShortfall,
            "the composer floats above the row: composer=\(bounds.frame) row=\(bar.frame)"
        )
    }

    /// The row up in portrait, then turned to landscape and back: the composer sits on the row each way. The
    /// composer rises by the keyboard's inset, which iOS takes from the row's frame as it becomes the accessory, so
    /// a row that kept its standing height on its side left the composer 17 pt above it.
    func testTheComposerSitsOnTheSpellingRowThroughATurn() {
        launchPortraitWithTheKeyboardUp()
        let field = openComposerAndType("teh several")
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("teh", timeout: 3), "underlined \(flagged.value ?? "")")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: 4 + Self.composerCharacterWidth * 1.5, dy: 13)).tap()
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3), "tapping the word offered nothing")
        let bar = app.descendants(matching: .any)["terminal.composer.spelling"].firstMatch
        let bounds = app.otherElements["terminal.composer.bounds"]

        func assertSitsOnTheRow(_ step: String) {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertTrue(bar.exists, "\(step): no spelling row")
            attachScreenshot(named: "spelling-row-turn-\(step)")
            XCTAssertEqual(
                bounds.frame.maxY, bar.frame.minY, accuracy: 3,
                "\(step): the composer doesn't sit on the row: composer=\(bounds.frame) row=\(bar.frame) "
                    + "keyboard=\(app.keyboards.firstMatch.frame)"
            )
        }

        assertSitsOnTheRow("portrait")
        turn(to: .landscapeLeft)
        assertSitsOnTheRow("landscape")
        turn(to: .portrait)
        assertSitsOnTheRow("portrait-again")
    }

    /// In landscape SwiftUI's keyboard safe area is 4 pt shorter than the keyboard's frame (160 pt of a 164 pt
    /// keyboard on an iPhone 17), so the chrome's 2 pt bottom margin is all that sits over the keys' top edge; the
    /// composer's controls stay clear of it.
    private static let landscapeKeyboardInsetShortfall: CGFloat = 3

    /// One character of the composer's monospaced font at its default size: a portrait field 364 pt wide holds 46.
    private static let composerCharacterWidth: CGFloat = 364.0 / 46

    private func launchPortraitWithTheKeyboardUp() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        if !waitForSoftwareKeyboardOnScreen(timeout: 2) {
            let toggle = app.buttons["terminal.keyboard"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
        }
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 8), "the software keyboard didn't come up")
    }

    private func openComposerAndType(_ text: String) -> XCUIElement {
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))
        field.typeText(text)
        return field
    }

    /// Turns the phone with the keyboard up and waits for the keyboard and the layout to settle.
    private func turnToLandscape() { turn(to: .landscapeLeft) }

    private func turn(to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let window = app.windows.firstMatch
        let wide = orientation.isLandscape
        let deadline = Date().addingTimeInterval(5)
        while (window.frame.width > window.frame.height) != wide, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(
            window.frame.width > window.frame.height, wide,
            "the app didn't turn: window=\(window.frame) app=\(app.frame) keyboard=\(app.keyboards.firstMatch.frame) "
                + "orientation=\(XCUIDevice.shared.orientation.rawValue)"
        )
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard went away on turning")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    /// The composer's bottom is on `top` (within a point, plus the composer's own margin below it), its send
    /// row and + above it, and its draft above the send row.
    private func assertComposerStands(
        on top: CGFloat, below name: String, checksTop: Bool = true, slack: CGFloat = 1,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let field = app.textViews["terminal.composer.field"]
        let send = app.buttons["terminal.composer.send"]
        let attach = app.buttons["terminal.composer.attachments"]
        let bounds = app.otherElements["terminal.composer.bounds"]
        XCTAssertTrue(bounds.waitForExistence(timeout: 3), file: file, line: line)
        let frames = "top=\(top) keyboard=\(app.keyboards.firstMatch.frame) composer=\(bounds.frame) "
            + "field=\(field.frame) send=\(send.frame) attach=\(attach.frame) screen=\(app.frame)"
        XCTAssertLessThanOrEqual(send.frame.maxY, top + 0.5, "the send button is under \(name): \(frames)", file: file, line: line)
        XCTAssertLessThanOrEqual(attach.frame.maxY, top + 0.5, "the + is under \(name): \(frames)", file: file, line: line)
        XCTAssertLessThanOrEqual(bounds.frame.maxY, top + slack, "the composer runs under \(name): \(frames)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            bounds.frame.maxY, top - 24, "the composer floats far above \(name): \(frames)", file: file, line: line
        )
        if checksTop {
            XCTAssertGreaterThan(
                bounds.frame.minY, app.frame.minY + 60, "the composer grew past the top: \(frames)", file: file, line: line
            )
        }
        XCTAssertLessThanOrEqual(
            field.frame.maxY, send.frame.minY + 0.5, "the draft runs over the send row: \(frames)", file: file, line: line
        )
    }

    func testComposerAttachmentMenuOpensWithKeyboardUpAndKeepsIt() {
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let composerField = app.textViews["terminal.composer.field"]
        XCTAssertTrue(composerField.waitForExistence(timeout: 3))
        composerField.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))

        let attachmentButton = app.buttons["terminal.composer.attachments"]
        let photosRow = app.buttons["terminal.composer.attachments.photos"]
        let filesRow = app.buttons["terminal.composer.attachments.files"]
        let keyboard = app.keyboards.firstMatch
        let composerBounds = app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch

        attachmentButton.tap()
        XCTAssertTrue(photosRow.waitForExistence(timeout: 2))
        XCTAssertEqual(photosRow.label, "Photos")
        XCTAssertEqual(filesRow.label, "Files")
        XCTAssertLessThan(photosRow.frame.maxY, filesRow.frame.maxY)
        XCTAssertTrue(keyboard.exists, "Opening the menu must leave the keyboard up.")
        attachScreenshot(named: "composer-attachment-menu-keyboard-up")

        // On iOS 26 and 27 the app's own menu hangs below the composer over the keyboard, and a touch on the keys
        // closes it and types nothing. On other versions the + opens Apple's standard menu.
        if Self.showsTheAppsOwnAttachmentMenu {
            XCTAssertEqual(
                filesRow.frame.minX,
                composerBounds.frame.minX,
                accuracy: 1,
                "The menu starts at the composer's left edge."
            )
            XCTAssertGreaterThan(
                filesRow.frame.maxY,
                composerBounds.frame.maxY,
                "The menu hangs below the composer."
            )
            keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            XCTAssertTrue(photosRow.waitForNonExistence(timeout: 2))
            XCTAssertTrue(
                app.staticTexts["terminal.composer.placeholder"].exists,
                "The key under the touch must not type."
            )
            XCTAssertTrue(keyboard.exists)
            attachmentButton.tap()
            XCTAssertTrue(photosRow.waitForExistence(timeout: 2))
        }

        // A tap or a drag on the terminal closes it too.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.2)).tap()
        XCTAssertTrue(photosRow.waitForNonExistence(timeout: 2))
        XCTAssertTrue(keyboard.exists)
        attachmentButton.tap()
        XCTAssertTrue(photosRow.waitForExistence(timeout: 2))
        let terminalDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        terminalDrag.press(forDuration: 0.05, thenDragTo: terminalDrag.withOffset(CGVector(dx: 0, dy: 120)))
        XCTAssertTrue(photosRow.waitForNonExistence(timeout: 2), "A drag outside the menu closes it.")
        XCTAssertTrue(keyboard.exists)

        // Photos opens the picker; cancelling it gives the keyboard back to the composer.
        attachmentButton.tap()
        XCTAssertTrue(photosRow.waitForExistence(timeout: 2))
        photosRow.tap()
        let cancelPicker = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelPicker.waitForExistence(timeout: 10))
        cancelPicker.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5))
        XCTAssertFalse(photosRow.exists)

        // With the keyboard down the menu is drawn in the composer, above the bottom of the screen, and a tap on the
        // terminal closes it without bringing the keyboard back.
        let handle = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"]
        XCTAssertTrue(handle.waitForExistence(timeout: 3))
        let dragStart = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        dragStart.press(forDuration: 0.05, thenDragTo: dragStart.withOffset(CGVector(dx: 0, dy: 14)))
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "attachment menu, keyboard down"))
        attachmentButton.tap()
        XCTAssertTrue(photosRow.waitForExistence(timeout: 2))
        XCTAssertLessThanOrEqual(filesRow.frame.maxY, app.frame.maxY, "The menu fits above the bottom of the screen.")
        if Self.showsTheAppsOwnAttachmentMenu {
            XCTAssertEqual(filesRow.frame.minX, composerBounds.frame.minX, accuracy: 1)
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.2)).tap()
        XCTAssertTrue(photosRow.waitForNonExistence(timeout: 2))
        XCTAssertFalse(isSoftwareKeyboardOnScreen(keyboard), "Closing the menu leaves the keyboard down.")
    }

    /// The iOS versions on which the app draws its own attachment menu (`GhosttyKeyboardWindowTracker.isSupported`).
    private static var showsTheAppsOwnAttachmentMenu: Bool {
        if #available(iOS 28.0, *) { return false }
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// The viewer acts on the attachment it shows: opening a chip shows that attachment, markup keeps it in view, and
    /// Remove takes out the one in view. The picture on screen is read from a screenshot, since the selection alone
    /// can name one attachment while another is shown.
    func testAttachmentViewerActsOnTheAttachmentItShows() {
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("draft")
        pasteSolidPicture(.red, into: field)
        pasteSolidPicture(.blue, into: field)

        let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Preview Pasted image"))
        XCTAssertTrue(waitForCount(of: chips, toBe: 2, timeout: 10))
        // Compared after the viewer closes; what typing put there is not this test's concern.
        let draft = field.value as? String
        let secondChip = chips.element(boundBy: 1)
        XCTAssertTrue(waitUntil(secondChip, isEnabled: true, timeout: 10))
        // A touch at the chip: XCUITest counts it as not hittable after the pastes, though a finger opens it.
        secondChip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let markup = app.buttons["terminal.attachments.preview.markup-selected"]
        XCTAssertTrue(markup.waitForExistence(timeout: 5))
        XCTAssertEqual(solidPictureInView(), .blue, "Opening the second chip shows the second picture.")
        attachScreenshot(named: "attachment-drawer")

        let pager = app.descendants(matching: .any)["terminal.attachments.preview.pager"].firstMatch
        pager.swipeRight()
        XCTAssertTrue(waitForSolidPicture(.red, timeout: 8), "Swiping right shows the first picture.")
        pager.swipeLeft()
        XCTAssertTrue(waitForSolidPicture(.blue, timeout: 8), "Swiping left shows the second picture again.")

        markup.tap()
        let cancel = app.buttons["terminal.attachments.markup.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(markup.waitForExistence(timeout: 5))
        XCTAssertEqual(solidPictureInView(), .blue, "Cancelling markup keeps the same picture in view.")

        // A stroke away from the middle, saved.
        let canvas = app.descendants(matching: .any)["terminal.attachments.markup.canvas"]
        let undo = app.buttons["terminal.attachments.markup.undo"]
        let done = app.buttons["terminal.attachments.markup.done"]
        markup.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        drawStroke(on: canvas)
        XCTAssertTrue(waitUntil(undo, isEnabled: true, timeout: 3), "A stroke can be undone.")
        attachScreenshot(named: "attachment-markup-palette")
        done.tap()
        XCTAssertTrue(markup.waitForExistence(timeout: 5))
        XCTAssertEqual(solidPictureInView(), .blue, "Saving markup keeps the same picture in view.")

        // Undo reaches only this markup's strokes: not the one saved before, nor the draft typed before it.
        markup.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        drawStroke(on: canvas)
        XCTAssertTrue(waitUntil(undo, isEnabled: true, timeout: 3))
        undo.tap()
        XCTAssertTrue(
            waitUntil(undo, isEnabled: false, timeout: 3),
            "With its one stroke undone, markup has nothing left to undo."
        )
        done.tap()
        XCTAssertTrue(markup.waitForExistence(timeout: 5))
        XCTAssertEqual(solidPictureInView(), .blue)

        app.buttons["terminal.attachments.preview.remove"].tap()
        XCTAssertTrue(waitForCount(of: app.buttons.matching(identifier: "terminal.attachments.preview.thumbnail"), toBe: 0, timeout: 5))
        XCTAssertEqual(solidPictureInView(), .red, "Remove takes out the picture in view and shows the other.")
        app.buttons["terminal.attachments.preview.close"].firstMatch.tap()
        XCTAssertTrue(waitForCount(of: chips, toBe: 1, timeout: 5))
        XCTAssertEqual(field.value as? String, draft, "The viewer leaves the draft as it was.")
    }

    /// A video in the composer shows a still from it, marked with its length, in place of a file tile. The app
    /// attaches a 13 second test movie as a picked one, since UI tests can't reach the photo library.
    func testAVideoAttachmentShowsAStillWithItsLength() {
        app.launchEnvironment["VOICEMUX_UI_TEST_COMPOSER_VIDEO"] = "1"
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        hideKeyboardIfPresent()
        app.buttons["terminal.composer.toggle"].tap()

        let chip = app.buttons["Preview Video"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        let hasLength = expectation(for: NSPredicate(format: "value == %@", "0:13"), evaluatedWith: chip)
        wait(for: [hasLength], timeout: 15)
        XCTAssertEqual(chip.frame.width, chip.frame.height, accuracy: 2, "A still fills a square chip, as a photo's does.")
        XCTAssertLessThan(chip.frame.width, 100, "Not the wide file tile.")
        attachScreenshot(named: "video-attachment-chip")
    }

    enum SolidPicture: Equatable {
        case red, blue

        var color: UIColor {
            switch self {
            case .red: UIColor(red: 1, green: 0, blue: 0, alpha: 1)
            case .blue: UIColor(red: 0, green: 0, blue: 1, alpha: 1)
            }
        }
    }

    /// Pastes a solid picture with the field's own Paste, as a person would.
    func pasteSolidPicture(_ picture: SolidPicture, into field: XCUIElement) {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).pngData { context in
            picture.color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        field.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 3))
        paste.tap()
    }

    /// Which solid picture fills the middle of the screen, or nil for anything else.
    private func solidPictureInView() -> SolidPicture? {
        let screenshot = XCUIScreen.main.screenshot().image
        guard let image = screenshot.cgImage else { return nil }
        // The middle of the picture: the pager's, as the drawer may sit at half height.
        let pager = app.descendants(matching: .any)["terminal.attachments.preview.pager"].firstMatch
        let middle = pager.exists && !pager.frame.isEmpty
            ? CGPoint(x: pager.frame.midX, y: pager.frame.midY)
            : CGPoint(x: screenshot.size.width / 2, y: screenshot.size.height / 2)
        let scale = CGFloat(image.width) / screenshot.size.width
        let center = CGRect(x: Int(middle.x * scale), y: Int(middle.y * scale), width: 1, height: 1)
        guard let pixel = image.cropping(to: center) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        let (red, blue) = (Int(rgba[0]), Int(rgba[2]))
        if red > 180, blue < 80 { return .red }
        if blue > 180, red < 80 { return .blue }
        return nil
    }

    /// A short stroke on the left of the picture, which fills the width of the screen in the middle of it, clear of
    /// the middle the picture checks read.
    private func drawStroke(on canvas: XCUIElement) {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.42))
            .press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.46)))
    }

    private func waitUntil(_ element: XCUIElement, isEnabled: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.isEnabled == isEnabled { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return element.exists && element.isEnabled == isEnabled
    }

    private func waitForSolidPicture(_ picture: SolidPicture, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if solidPictureInView() == picture { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return solidPictureInView() == picture
    }

    func waitForCount(of query: XCUIElementQuery, toBe count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if query.count == count { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return query.count == count
    }

    func testCanKeepMultipleSimulatorSessionsActive() {
        launchSeededSimulatorTerminal(attachesTmux: false)
        openHomeFromTerminal()

        let firstOpenSession = activeSessionRows.firstMatch
        XCTAssertTrue(firstOpenSession.waitForExistence(timeout: 5))
        if firstOpenSession.isHittable {
            firstOpenSession.tap()
        } else {
            firstOpenSession.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
        openHomeFromTerminal()

        openNewSessionFromLibrary()

        let sessionName = app.textFields["connection.session"]
        XCTAssertTrue(sessionName.waitForExistence(timeout: 2))
        XCTAssertFalse(app.textFields["connection.name"].waitForExistence(timeout: 0.5))
        XCTAssertFalse(app.secureTextFields["connection.password"].exists)
        sessionName.tap()
        typeTextAndConfirm("logs", into: sessionName)
        app.swipeUp()
        XCTAssertTrue(app.buttons["connection.save"].waitForExistence(timeout: 2))
        saveConnectionAndWaitForTerminal()
        openHomeFromTerminal()

        let runningSessions = activeSessionRows
        XCTAssertTrue(runningSessions.element(boundBy: 1).waitForExistence(timeout: 5))
    }

    /// At every font size the terminal runs to the screen's bottom edge under the toolbar: the rows drawn under it
    /// start at the grid's last row, which ends short of the terminal's bottom edge by part of a row that depends
    /// on the font, and still reach the screen's edge, so no row is cut off above it.
    func testTheTerminalReachesTheScreensBottomEdgeAtEveryFontSize() {
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let bottom = app.descendants(matching: .any)["terminal.surface.bottom"].firstMatch
        var size = 10
        for steps in [0, 3, 3, 3, 3, 3] {
            if steps > 0 {
                openHomeFromTerminal()
                app.buttons["library.settings"].tap()
                XCTAssertTrue(settingsForm.waitForExistence(timeout: 2))
                if !app.steppers["settings.font-size.stepper"].waitForExistence(timeout: 1) { tapFontDefaultToggle() }
                let stepper = app.steppers["settings.font-size.stepper"]
                XCTAssertTrue(stepper.waitForExistence(timeout: 2))
                for _ in 0..<steps { stepper.buttons.element(boundBy: 1).tap() }
                size += steps
                app.navigationBars["Settings"].buttons.firstMatch.tap()
                app.buttons["library.active-session.show"].firstMatch.tap()
                waitForLiveTerminalReady(timeout: 10)
                hideKeyboardIfPresent()
            }
            XCTAssertTrue(bottom.waitForExistence(timeout: 5))
            let screenBottom = app.windows.firstMatch.frame.maxY
            let onTheEdge = NSPredicate { _, _ in Self.aRowEndsOnTheEdge(probe: bottom, screenBottom: screenBottom) }
            let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: onTheEdge, object: nil)], timeout: 3)
            XCTAssertEqual(
                result, .completed,
                "at font size \(size) the terminal ends at \(bottom.frame.maxY), rows \(bottom.value ?? "?") pt, the screen at \(screenBottom)"
            )
        }
    }

    /// The terminal reaches the screen's bottom edge, and a row ends exactly on it (within 0.5 pt): the surface
    /// runs past it only by whole rows. The probe's value is the row height.
    nonisolated static func aRowEndsOnTheEdge(probe: XCUIElement, screenBottom: CGFloat) -> Bool {
        guard let text = probe.value as? String, let cell = Double(text), cell > 0 else { return false }
        let over = Double(probe.frame.maxY - screenBottom)
        guard over >= -0.5 else { return false }
        let remainder = over.truncatingRemainder(dividingBy: cell)
        return min(remainder, cell - remainder) <= 0.5
    }

    func testSettingsExposeFontAndThemeControls() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        XCTAssertTrue(settingsForm.waitForExistence(timeout: 2))
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 2))
        tapFontDefaultToggle()
        let fontSize = app.descendants(matching: .any)["settings.font-size"]
        XCTAssertTrue(fontSize.waitForExistence(timeout: 2))
        XCTAssertEqual(fontSize.label, "Font size, 10")
        let stepper = app.steppers["settings.font-size.stepper"]
        XCTAssertTrue(stepper.waitForExistence(timeout: 2))
        stepper.buttons.element(boundBy: 1).tap()
        let incremented = expectation(
            for: NSPredicate(format: "label == %@", "Font size, 11"),
            evaluatedWith: fontSize
        )
        wait(for: [incremented], timeout: 3)

        let themeButton = app.descendants(matching: .any)["settings.theme"]
        XCTAssertTrue(themeButton.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Mocha"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Latte"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme.preview"].waitForExistence(timeout: 2))
        app.buttons["Mocha"].tap()
        XCTAssertTrue(app.staticTexts["Catppuccin Mocha"].waitForExistence(timeout: 2))

        let legacyRSAHostKeys = app.switches["settings.allow-insecure-rsa"]
        scrollSettings { legacyRSAHostKeys.exists }
        XCTAssertTrue(legacyRSAHostKeys.waitForExistence(timeout: 2))
        XCTAssertEqual(legacyRSAHostKeys.label, "Allow older RSA host keys")
    }

    func testSettingsShowHapticsSwitchesOnByDefault() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        let bellsAndAgents = app.switches["settings.haptics.bells-and-agents"]
        let keysAndButtons = app.switches["settings.haptics.keys-and-buttons"]
        scrollSettings { keysAndButtons.isHittable }
        XCTAssertTrue(bellsAndAgents.waitForExistence(timeout: 2))
        XCTAssertTrue(keysAndButtons.waitForExistence(timeout: 2))
        XCTAssertEqual(bellsAndAgents.value as? String, "1")
        XCTAssertEqual(keysAndButtons.value as? String, "1")
        attachScreenshot(named: "settings-haptics")
    }

    /// Keep screen on starts off, and once turned on it stays on when Settings is opened again.
    func testKeepScreenOnIsOffByDefaultAndStaysOn() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        let keepScreenOn = app.switches["settings.keep-screen-on"]
        scrollSettings { isTappableInSettings(keepScreenOn) }
        XCTAssertTrue(keepScreenOn.waitForExistence(timeout: 2))
        XCTAssertEqual(keepScreenOn.label, "Keep screen on")
        XCTAssertEqual(keepScreenOn.value as? String, "0")
        keepScreenOn.switches.firstMatch.tap()
        XCTAssertEqual(keepScreenOn.value as? String, "1")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()
        scrollSettings { keepScreenOn.isHittable }
        XCTAssertTrue(keepScreenOn.waitForExistence(timeout: 2))
        XCTAssertEqual(keepScreenOn.value as? String, "1", "the setting didn't stay on")
    }

    /// Settings' Export Logs builds a file holding this device's header and the launch's line, and offers it in the
    /// share sheet.
    func testExportLogsOffersAFileWithTheHeaderAndTheLaunch() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        let export = app.buttons["settings.export-logs"]
        scrollSettings { isTappableInSettings(export) }
        XCTAssertTrue(export.waitForExistence(timeout: 2))
        export.tap()

        let shareSheet = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'ActivityListView' OR identifier == 'UIActivityContentView'")
        ).firstMatch
        let sheetOrCopy = shareSheet.waitForExistence(timeout: 8) || app.buttons["Copy"].waitForExistence(timeout: 2)
        attachScreenshot(named: "export-logs-share-sheet")
        XCTAssertTrue(sheetOrCopy, "no share sheet")
        XCTAssertEqual(export.value as? String, "VoiceMux logs; launch")
    }

    func testFreshPhoneInstallShowsMultipaneZoomDefaultEnabled() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        // Below the fold on a smaller phone, where the form makes no row until it is scrolled to.
        let zoom = app.switches["settings.zoom-multipane-windows-by-default"]
        XCTAssertTrue(scrollSettings { zoom.exists })
        XCTAssertEqual(zoom.value as? String, "1")
    }

    func testSettingsOpenShortcutCollections() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        // Wholly on screen: Settings is long enough now that the row can exist half under the bottom edge, where a
        // tap lands on the home indicator.
        let shortcuts = app.buttons["settings.shortcuts"]
        XCTAssertTrue(scrollSettings { shortcuts.exists && settingsForm.frame.contains(shortcuts.frame) }, "\(shortcuts.frame)")
        shortcuts.tap()

        XCTAssertTrue(app.navigationBars["Shortcuts"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Collections"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["Edit"].exists)
        XCTAssertTrue(app.buttons["Add Collection"].exists)
        XCTAssertFalse(app.buttons["Close Shortcuts"].exists)
        attachScreenshot(named: "settings-shortcuts-shared-chrome")
    }

    func testToolbarKeyPagesSwipeArmAndOpenShortcuts() {
        launchWithTwoPagesOfToolbarKeys()

        let keys = (0..<12).map { app.buttons["terminal.toolbar-key.\($0)"] }
        XCTAssertEqual(keys.prefix(3).map { $0.label }, ["Control", "Escape", "Tab"])
        XCTAssertTrue(isOnShownKeyPage(keys[0]))
        let second = secondKeyPageStart(keys)
        attachScreenshot(named: "toolbar-key-pages-1-keyboard-hidden")

        // A swipe that starts on a key changes page instead of pressing it.
        swipeToolbarKeys(from: keys[1], toLeft: true)
        XCTAssertTrue(waitUntilOnShownPage(keys[second]))
        XCTAssertEqual(keys[7...8].map { $0.label }, ["Shift", "Alt"])
        XCTAssertTrue(isOnShownKeyPage(keys[7]) && isOnShownKeyPage(keys[8]))
        XCTAssertFalse(isOnShownKeyPage(keys[0]))
        attachScreenshot(named: "toolbar-key-pages-2-keyboard-hidden")

        keys[7].tap()
        XCTAssertEqual(keys[7].value as? String, "Armed")
        attachScreenshot(named: "toolbar-key-pages-2-shift-armed")
        swipeToolbarKeys(from: keys[second], toLeft: false)
        XCTAssertTrue(waitUntilOnShownPage(keys[0]))
        swipeToolbarKeys(from: keys[0], toLeft: true)
        XCTAssertTrue(waitUntilOnShownPage(keys[second]))
        keys[7].tap()
        XCTAssertNotEqual(keys[7].value as? String, "Armed")

        // Alt brings the keyboard up, as Control does.
        keys[8].tap()
        XCTAssertEqual(keys[8].value as? String, "Armed")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        keys[8].tap()
        swipeToolbarKeys(from: keys[7], toLeft: false)
        XCTAssertTrue(waitUntilOnShownPage(keys[0]))

        // Every page's first key opens Shortcuts when held.
        swipeToolbarKeys(from: keys[1], toLeft: true)
        XCTAssertTrue(waitUntilOnShownPage(keys[second]))
        keys[second].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 2))
        attachScreenshot(named: "toolbar-key-pages-2-first-key-shortcuts")
    }

    /// A swipe that starts on any key of the page turns the page and presses nothing: the key's press feedback starts
    /// at touch-down, and the swipe still belongs to the page scroll view.
    func testToolbarSwipeFromEveryKeyTurnsPage() {
        launchWithTwoPagesOfToolbarKeys()
        let keys = (0..<12).map { app.buttons["terminal.toolbar-key.\($0)"] }
        XCTAssertTrue(keys[0].waitForExistence(timeout: 5))
        let second = secondKeyPageStart(keys)
        for slot in 0..<3 {
            swipeToolbarKeys(from: keys[slot], toLeft: true)
            XCTAssertTrue(waitUntilOnShownPage(keys[second]), "A swipe from key \(slot) didn't turn the page")
            XCTAssertNotEqual(keys[0].value as? String, "Armed", "A swipe from key \(slot) armed ctrl")
            swipeToolbarKeys(from: keys[second], toLeft: false)
            XCTAssertTrue(waitUntilOnShownPage(keys[0]))
        }
    }

    /// A key answers anywhere in its frame, not only inside its smaller armed disc: its corners, outside the disc, arm
    /// and disarm it.
    func testToolbarKeyCornersOutsideTheDiscStillTap() {
        launchSeededSimulatorTerminal()
        let ctrl = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(ctrl.waitForExistence(timeout: 5))
        let frame = ctrl.frame
        let inset: CGFloat = 1.5
        XCTAssertGreaterThan(hypot(frame.width / 2 - inset, frame.height / 2 - inset), 16, "The corners aren't outside the disc")
        let origin = ctrl.coordinate(withNormalizedOffset: .zero)

        origin.withOffset(CGVector(dx: inset, dy: inset)).tap()
        XCTAssertEqual(ctrl.value as? String, "Armed")
        origin.withOffset(CGVector(dx: frame.width - inset, dy: frame.height - inset)).tap()
        XCTAssertNotEqual(ctrl.value as? String, "Armed")
    }

    /// Every toolbar control takes touches over at least 44 points of height, and across over its own width, half
    /// of each gap to a neighbour and, at a group's ends, the group's padding: the touch areas meet with no dead
    /// strip, the ends reach 44 points, and the six default keys still fit the first page.
    func testToolbarTouchTargetsMeetWithNoDeadStripsAndTheDefaultsFitOnePage() {
        // The history key shows once the pane has commands to list; without tmux options the simulated server
        // leaves the pane's shell unasked.
        app.launchEnvironment["VOICEMUX_UI_TEST_SHELL_HISTORY"] = "ls"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        launchSeededSimulatorTerminal()
        let keys = (0..<6).map { app.buttons["terminal.toolbar-key.\($0)"] }
        XCTAssertTrue(keys[5].waitForExistence(timeout: 5))
        XCTAssertEqual(keys.map { $0.label }, ["Control", "Escape", "Alt", "Shift", "Tab", "Shell History"])
        XCTAssertFalse(app.buttons["terminal.toolbar-key.6"].exists, "a seventh default key")
        let screen = app.windows.firstMatch.frame
        // One page: the keys only page, in a scroll view, when they don't all fit.
        XCTAssertFalse(app.scrollViews["terminal.toolbar-keys"].exists, "the default keys don't fit one page")
        for key in keys {
            XCTAssertTrue(key.isHittable, "\(key.label) isn't on screen")
            XCTAssertGreaterThanOrEqual(key.frame.height, 44 - 0.01, "\(key.label) is \(key.frame.height) points tall")
            XCTAssertGreaterThanOrEqual(key.frame.width, 40, "\(key.label) is \(key.frame.width) points wide")
        }
        for (left, right) in zip(keys, keys.dropFirst()) {
            XCTAssertEqual(left.frame.maxX, right.frame.minX, accuracy: 0.5, "a dead strip after \(left.label)")
        }
        let composer = app.buttons["terminal.composer.toggle"]
        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertEqual(composer.frame.maxX, keyboard.frame.minX, accuracy: 0.5, "a dead strip between composer and keyboard")
        for control in [keys[0], keys[5], composer, keyboard] {
            XCTAssertGreaterThanOrEqual(control.frame.width, 44 - 0.01, "\(control.label) is \(control.frame.width) points wide")
            XCTAssertGreaterThanOrEqual(control.frame.height, 44 - 0.01, "\(control.label) is \(control.frame.height) points tall")
        }
        XCTAssertLessThanOrEqual(keys[5].frame.maxX, composer.frame.minX + 0.5, "the keys' and buttons' areas overlap")
        XCTAssertGreaterThanOrEqual(keys[0].frame.minX, screen.minX)
        XCTAssertLessThanOrEqual(keyboard.frame.maxX, screen.maxX)

        // A touch in the gap between keys, and one in the group's padding beyond the first key, each lands on a key.
        let gap = keys[0].coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -0.25, dy: 0))
        gap.tap()
        XCTAssertEqual(keys[0].value as? String, "Armed", "the gap after ctrl is dead")
        keys[0].coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 1, dy: 0)).tap()
        XCTAssertNotEqual(keys[0].value as? String, "Armed", "the group's padding before ctrl is dead")
        attachScreenshot(named: "toolbar-touch-targets")
    }

    /// The first time the keys have a second page they glide toward it and back, or stay still under Reduce Motion
    /// (VOICEMUX_EXPECT_REDUCE_MOTION=1, with Reduce Motion set on the simulator beforehand).
    func testToolbarFirstTimeGlide() {
        let reduceMotion = ProcessInfo.processInfo.environment["VOICEMUX_EXPECT_REDUCE_MOTION"] == "1"
        // As on a first run: the glide hasn't played.
        app.launchArguments = ["-terminal.toolbar.pagesGlideShown", "NO"]
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TEST_TOOLBAR_GLIDE": "1",
                "VOICEMUX_UI_TEST_TOOLBAR_KEYS": Self.twoPagesOfToolbarKeys,
                "VOICEMUX_UI_TEST_INPUT_READY": "1",
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_NAME": "UI Test Server",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
                "VOICEMUX_DEBUG_TMUX_SESSION": "ui-test",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 5))
        session.tap()

        // Sampled from the tap on, with no waits, which would let the glide pass unseen; it starts once the
        // session's keys are usable.
        let travel = sideTravel(of: app.buttons["terminal.toolbar-key.0"], for: 6)
        if reduceMotion {
            XCTAssertLessThan(travel, 1, "The keys moved under Reduce Motion")
        } else {
            XCTAssertGreaterThan(travel, 15, "The keys didn't glide")
        }
    }

    /// Finds how long the first key must be held before Shortcuts opens, by pressing for longer each time.
    func testFirstKeyHoldThresholdSweep() {
        launchSeededSimulatorTerminal()
        let durations = ProcessInfo.processInfo.environment["VOICEMUX_HOLD_SWEEP_FINE"] == "1"
            ? [0.34, 0.36, 0.38, 0.40, 0.42, 0.44, 0.46, 0.50]
            : [0.30, 0.35, 0.40, 0.45, 0.50, 0.60, 0.70]
        let lines = sweepFirstKeyHold(durations)
        if durations.contains(0.30) {
            XCTAssertTrue(lines.contains("0.30 s: no"), "a 0.3 s press opened Shortcuts")
        }
        XCTAssertTrue(lines.contains("0.50 s: opened"), "a 0.5 s hold didn't open Shortcuts")
        let note = XCTAttachment(string: lines.joined(separator: "\n"))
        note.name = "hold-sweep"
        note.lifetime = .keepAlways
        add(note)
        print("HOLD_SWEEP\n" + lines.joined(separator: "\n"))
    }

    func testSettingsConfigureAndResetToolbarKeys() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 5))
        app.buttons["library.settings"].tap()

        let toolbarKeys = app.buttons["settings.toolbar-keys"]
        if !toolbarKeys.waitForExistence(timeout: 1) {
            scrollSettings { toolbarKeys.exists }
        }
        XCTAssertTrue(toolbarKeys.waitForExistence(timeout: 2))
        XCTAssertEqual(toolbarKeys.value as? String, "Control, Escape, Alt, Shift, Tab, Shell History")
        attachScreenshot(named: "settings-toolbar-keys-row-default")
        toolbarKeys.tap()

        XCTAssertTrue(app.navigationBars["Toolbar & Composer"].waitForExistence(timeout: 2))
        let first = app.buttons["settings.toolbar-keys.slot.0"]
        let second = app.buttons["settings.toolbar-keys.slot.1"]
        let third = app.buttons["settings.toolbar-keys.slot.2"]
        XCTAssertEqual(first.value as? String, "Control")
        XCTAssertEqual(second.value as? String, "Escape")
        XCTAssertEqual(third.value as? String, "Alt")
        attachScreenshot(named: "settings-toolbar-keys-default")

        first.tap()
        XCTAssertTrue(app.navigationBars["Key 1"].waitForExistence(timeout: 2))
        attachScreenshot(named: "settings-toolbar-keys-picker")
        selectToolbarKey("Page Down")
        XCTAssertEqual(first.value as? String, "Page Down")

        second.tap()
        XCTAssertTrue(app.navigationBars["Key 2"].waitForExistence(timeout: 2))
        selectToolbarKey("Page Down")
        XCTAssertEqual(second.value as? String, "Page Down")

        third.tap()
        XCTAssertTrue(app.navigationBars["Key 3"].waitForExistence(timeout: 2))
        selectToolbarKey("Home")
        XCTAssertEqual(third.value as? String, "Home")
        attachScreenshot(named: "settings-toolbar-keys-customized")

        let add = app.buttons["settings.toolbar-keys.add"]
        if !add.waitForExistence(timeout: 1) { app.swipeUp() }
        add.tap()
        let shift = app.buttons["settings.toolbar-keys.add.shift"]
        XCTAssertTrue(shift.waitForExistence(timeout: 2))
        shift.tap()
        let added = app.buttons["settings.toolbar-keys.slot.6"]
        XCTAssertTrue(added.waitForExistence(timeout: 2))
        XCTAssertEqual(added.value as? String, "Shift")
        added.swipeLeft()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 2))
        app.buttons["Delete"].tap()
        XCTAssertFalse(added.waitForExistence(timeout: 1))

        let reset = app.buttons["settings.toolbar-keys.reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 2))
        reset.tap()

        XCTAssertEqual(first.value as? String, "Control")
        XCTAssertEqual(second.value as? String, "Escape")
        XCTAssertEqual(third.value as? String, "Alt")
        XCTAssertFalse(reset.exists)
        attachScreenshot(named: "settings-toolbar-keys-reset")
    }

    func testPrivateKeyAuthenticationFlowShowsActionsUntilKeySelected() {
        app.launchEnvironment["VOICEMUX_UI_TEST_PUBLIC_KEY_INSTALL_OUTCOME"] = "passwordRequired"
        launchSimulatorApp()
        openConnectionSetup()
        fillPublicKeyInstallationServerFields()

        if !app.buttons["Private Key"].waitForExistence(timeout: 1) {
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["Private Key"].waitForExistence(timeout: 2))
        app.buttons["Private Key"].tap()

        XCTAssertTrue(app.buttons["connection.private-key.import"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["connection.private-key.paste"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["connection.private-key.generate"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["Use a private key to sign in"].exists)

        app.buttons["connection.private-key.generate"].tap()

        XCTAssertTrue(app.staticTexts["Generated ED25519 key"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["connection.private-key.copy-public"].waitForExistence(timeout: 2))
        let install = app.buttons["connection.private-key.install"]
        XCTAssertTrue(install.waitForExistence(timeout: 2))
        install.tap()

        let password = app.secureTextFields["connection.private-key.install-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 2))
        password.tap()
        password.typeText("one-time-password")
        app.buttons["connection.private-key.install-confirm"].tap()

        let inlineStatus = app.staticTexts["connection.private-key.install-status"]
        XCTAssertTrue(inlineStatus.waitForExistence(timeout: 5))
        XCTAssertEqual(inlineStatus.label, "Installed")
        XCTAssertFalse(app.navigationBars["Install on Server"].exists)
        XCTAssertFalse(app.buttons["connection.private-key.install-cancel"].exists)
        XCTAssertTrue(app.buttons["connection.private-key.install"].exists)
        XCTAssertTrue(app.buttons["connection.private-key.install"].isEnabled)

        let host = app.textFields["connection.host"]
        tapFormField(host)
        host.typeText(".changed")
        XCTAssertTrue(
            waitForElementToDisappear(inlineStatus, timeout: 3),
            "Editing the host should invalidate the install confirmation."
        )

        XCTAssertTrue(app.buttons["connection.private-key.change"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["Ready"].exists)
        XCTAssertFalse(app.staticTexts["Add the public key to your server"].exists)
    }

    func testTailscaleAuthenticationIsExplicitAndHidesPassword() {
        launchSimulatorApp()
        openConnectionSetup()

        selectAuthentication("Tailscale SSH")

        let tailscaleInfo = app.descendants(matching: .any)["connection.authentication.tailscale-info"]
        XCTAssertTrue(tailscaleInfo.waitForExistence(timeout: 2))
        XCTAssertTrue(
            waitForElementToDisappear(
                app.secureTextFields["connection.password"],
                timeout: 2
            )
        )
        attachScreenshot(named: "tailscale-authentication-explicit")
    }

    func testTailscaleCheckOffersToOpenVerificationInBrowser() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TAILSCALE_CHECK_BANNER"] =
            "# Tailscale SSH requires an additional check.\n" +
            "# To authenticate, visit: https://login.tailscale.com/a/5fb81378394f\n"
        launchSimulatorApp()
        openConnectionSetup()
        fillTailscaleConnectionForm()

        selectAuthentication("Tailscale SSH")
        app.buttons["connection.save"].tap()

        let alert = app.alerts["Verify Tailscale SSH"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let openBrowser = alert.buttons["Open Browser"]
        XCTAssertTrue(openBrowser.isHittable)
        attachScreenshot(named: "tailscale-check-verification")

        openBrowser.tap()

        let browser = app.descendants(matching: .any)["tailscale-check.browser"]
        XCTAssertTrue(
            browser.waitForExistence(timeout: 5),
            "Verification should open in an in-app browser instead of a universal-link handler."
        )
        XCTAssertTrue(browser.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
        attachScreenshot(named: "tailscale-check-browser")
    }

    func testTailscaleCheckCanCancelAndReturnToSetup() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TAILSCALE_CHECK_BANNER"] =
            "# Tailscale SSH requires an additional check.\n" +
            "# To authenticate, visit: https://login.tailscale.com/a/5fb81378394f\n"
        launchSimulatorApp()
        openConnectionSetup()
        fillTailscaleConnectionForm()

        selectAuthentication("Tailscale SSH")
        app.buttons["connection.save"].tap()

        let alert = app.alerts["Verify Tailscale SSH"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel Connection"].tap()

        XCTAssertTrue(waitForElementToDisappear(alert, timeout: 2))
        XCTAssertTrue(app.textFields["connection.name"].exists)
        let save = app.buttons["connection.save"]
        let saveEnabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"),
            object: save
        )
        XCTAssertEqual(XCTWaiter.wait(for: [saveEnabled], timeout: 2), .completed)
        XCTAssertFalse(app.alerts["Couldn’t Add Server"].exists)
    }

    func testAlreadyInstalledPublicKeySkipsPasswordPrompt() {
        app.launchEnvironment["VOICEMUX_UI_TEST_PUBLIC_KEY_INSTALL_OUTCOME"] = "alreadyInstalled"
        launchSimulatorApp()
        openConnectionSetup()
        fillPublicKeyInstallationServerFields()

        if !app.buttons["Private Key"].waitForExistence(timeout: 1) {
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["Private Key"].waitForExistence(timeout: 2))
        app.buttons["Private Key"].tap()
        app.buttons["connection.private-key.generate"].tap()

        let install = app.buttons["connection.private-key.install"]
        XCTAssertTrue(install.waitForExistence(timeout: 2))
        install.tap()

        let inlineStatus = app.staticTexts["connection.private-key.install-status"]
        XCTAssertTrue(inlineStatus.waitForExistence(timeout: 5))
        XCTAssertEqual(inlineStatus.label, "Already installed")
        XCTAssertFalse(app.navigationBars["Install on Server"].exists)
        XCTAssertFalse(app.buttons["connection.private-key.install-cancel"].exists)
        XCTAssertTrue(app.buttons["connection.private-key.install"].exists)
        XCTAssertTrue(app.buttons["connection.private-key.install"].isEnabled)
        XCTAssertFalse(app.secureTextFields["connection.private-key.install-password"].exists)
    }

    func testLiveSSHSeededServerOpensReadyTerminalWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("render")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()

        waitForLiveTerminalReady(timeout: 60)
        sendTerminalCommand(
            "yes 'VOICEMUX_RENDER_CHECK ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789' | head -120"
        )
        assertLiveTerminalScreenshotContainsRenderedContent(minNonBackgroundPixels: 30_000)
    }

    /// A pane row in the navigation menu carries the pane's own name in tmux.
    func testLiveNavigationMenuShowsTmuxPaneNamesWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("pane-name")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
        waitForLiveTerminalInputReady(timeout: 10)
        if !app.keyboards.firstMatch.exists { app.buttons["terminal.keyboard"].tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()
        // A program names its pane with the title sequence, which tmux keeps as the pane's title.
        sendTerminalCommand("printf '\\033]2;VOICEMUXPANENAME\\033\\\\'")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        app.buttons["terminal.navigation.title"].tap()
        let window = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'"
        )).firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        window.tap()
        let named = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'VOICEMUXPANENAME'")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 5), "the pane row doesn't show tmux's pane name")
        attach(XCUIScreen.main.screenshot(), named: "pane-name-in-menu")
    }

    /// The bottom pane draws past tmux's grid, under the toolbar: blank there while at the bottom, so the
    /// prompt rests above the toolbar, and filled with history once scrolled back.
    func testLiveBottomOverscanShowsHistoryUnderToolbarWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("overscan")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
        waitForLiveTerminalInputReady(timeout: 10)
        // Open the keyboard first: its first-run card appears with it and would swallow the Return.
        if !app.keyboards.firstMatch.exists { app.buttons["terminal.keyboard"].tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()
        sendTerminalCommand("clear; seq -f 'OVERSCAN%06g' 1 600")
        // tmux itself must hold the output, whatever the app draws.
        recordLiveTmuxPaneCaptureExpectation(sessionName: sessionName, paneIndex: 1, marker: "OVERSCAN000600")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        // The strip under the toolbar is only terminal with the keyboard down.
        if isSoftwareKeyboardOnScreen(app.keyboards.firstMatch) { app.buttons["terminal.keyboard"].tap() }
        XCTAssertTrue(waitForElementToDisappear(app.keyboards.firstMatch, timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let key = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        // The strip from just below the toolbar keys to the screen's bottom edge: only overscan rows draw there.
        let strip = CGRect(
            x: app.frame.minX, y: key.frame.maxY + 12,
            width: app.frame.width, height: max(1, app.frame.maxY - key.frame.maxY - 12)
        )
        let atRest = XCUIScreen.main.screenshot()
        attach(atRest, named: "overscan-at-rest")
        let restStats = try XCTUnwrap(stripPixelStats(atRest, strip))

        let terminal = app.otherElements["terminal.screen"].firstMatch
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let scrolled = XCUIScreen.main.screenshot()
        attach(scrolled, named: "overscan-scrolled")
        let scrolledStats = try XCTUnwrap(stripPixelStats(scrolled, strip))

        // The edge fade tints the strip either way; text adds its many anti-aliased shades.
        XCTAssertGreaterThan(
            scrolledStats.distinctColors, restStats.distinctColors + 10,
            "Scrolled-back history should draw under the toolbar. rest=\(restStats) scrolled=\(scrolledStats)"
        )
    }

    /// tmux's first rows start just below the top bar, on a fresh screen and after `clear`, while history
    /// scrolled back draws on above them, under the status bar and the top bar.
    func testLiveTopOverscanKeepsFirstRowsBelowTopBarWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("toprow")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
        waitForLiveTerminalInputReady(timeout: 10)
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        // From the screen's top edge to the top bar's bottom: only rows above tmux's grid draw there.
        let bars = CGRect(x: app.frame.minX, y: app.frame.minY, width: app.frame.width,
                          height: max(1, title.frame.maxY + 4 - app.frame.minY))
        // The three rows just below the top bar, where tmux's first rows belong.
        let firstRows = CGRect(x: app.frame.minX, y: title.frame.maxY + 6, width: app.frame.width, height: 60)
        let fresh = XCUIScreen.main.screenshot()
        attach(fresh, named: "after-fresh-session")
        let freshRows = try XCTUnwrap(stripPixelStats(fresh, firstRows))
        XCTAssertGreaterThan(freshRows.distinctColors, 10, "A fresh prompt should be in view below the top bar. \(freshRows)")

        if !app.keyboards.firstMatch.exists { app.buttons["terminal.keyboard"].tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()
        sendTerminalCommand("seq -f 'TOPHIST%06g' 1 300; clear; echo TOPROW-1; echo TOPROW-2")
        recordLiveTmuxPaneCaptureExpectation(sessionName: sessionName, paneIndex: 1, marker: "TOPROW-2")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        if isSoftwareKeyboardOnScreen(app.keyboards.firstMatch) { app.buttons["terminal.keyboard"].tap() }
        XCTAssertTrue(waitForElementToDisappear(app.keyboards.firstMatch, timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let cleared = XCUIScreen.main.screenshot()
        attach(cleared, named: "after-clear")
        let clearedRows = try XCTUnwrap(stripPixelStats(cleared, firstRows))
        let clearedBars = try XCTUnwrap(stripPixelStats(cleared, bars))
        XCTAssertGreaterThan(clearedRows.distinctColors, 10, "Cleared rows should be in view below the top bar. \(clearedRows)")

        let terminal = app.otherElements["terminal.screen"].firstMatch
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let scrolled = XCUIScreen.main.screenshot()
        attach(scrolled, named: "after-scrolled")
        let scrolledBars = try XCTUnwrap(stripPixelStats(scrolled, bars))
        // The bars and the edge fade tint the strip either way; history text adds its many anti-aliased shades.
        XCTAssertGreaterThan(
            scrolledBars.nonBackgroundPixels, clearedBars.nonBackgroundPixels,
            "Scrolled-back history should draw under the top bar. cleared=\(clearedBars) scrolled=\(scrolledBars)"
        )
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func stripPixelStats(
        _ screenshot: XCUIScreenshot, _ frame: CGRect
    ) -> (distinctColors: Int, nonBackgroundPixels: Int)? {
        guard let cgImage = screenshot.image.cgImage, app.frame.width > 0, app.frame.height > 0 else { return nil }
        let scaleX = CGFloat(cgImage.width) / app.frame.width
        let scaleY = CGFloat(cgImage.height) / app.frame.height
        let crop = CGRect(x: frame.minX * scaleX, y: frame.minY * scaleY,
                          width: frame.width * scaleX, height: frame.height * scaleY)
        guard let snapshot = renderedPixels(cgImage: cgImage, crop: crop) else { return nil }
        return pixelStats(snapshot)
    }

    func testLiveCreatedShortcutExecutesInTmuxWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("shortcut")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
        waitForLiveTerminalInputReady(timeout: 10)

        let control = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.2)

        XCTAssertTrue(app.buttons["terminal.shortcuts.add"].waitForExistence(timeout: 2))
        app.buttons["terminal.shortcuts.add"].tap()
        XCTAssertTrue(app.navigationBars["New Shortcut"].waitForExistence(timeout: 2))

        let titleField = app.textFields["Title"].firstMatch
        XCTAssertTrue(titleField.waitForExistence(timeout: 2))
        titleField.tap()
        titleField.typeText("E2E")

        let textField = app.textFields["Text"].firstMatch
        XCTAssertTrue(textField.waitForExistence(timeout: 2))
        textField.tap()
        textField.typeText("echo VOICEMUXS")
        app.buttons["Save"].tap()
        XCTAssertFalse(app.navigationBars["New Shortcut"].waitForExistence(timeout: 2))

        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.2)
        let shortcut = app.buttons["E2E"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 2))
        shortcut.tap()
        XCTAssertFalse(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 2))

        RunLoop.current.run(until: Date().addingTimeInterval(1))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUXS"
        )
    }

    /// The bytes the default toolbar's keys send, read raw in the pane: a swipe that starts on a key sends nothing,
    /// Alt, Alt+Return and Shift send what a terminal sends for them, and a hold on the first key opens Shortcuts
    /// and sends nothing. (Shift-Tab left the default for shell history; on an iPhone 17 the six keys fit a page.)
    func testLiveToolbarKeyPagesSendTheirBytesWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("key-pages")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
        let keys = (0..<6).map { app.buttons["terminal.toolbar-key.\($0)"] }
        XCTAssertTrue(keys[0].waitForExistence(timeout: 5))

        // Each check reads what arrives within a few seconds in raw mode and prints a marker it builds at run
        // time, which the harness then finds in the pane.
        func expectBytes(_ marker: String, _ expected: String, seconds: Int = 6, then act: () -> Void) {
            sendTerminalCommand(
                "python3 -c 'import os,select,sys,termios,tty; f=sys.stdin.fileno(); o=termios.tcgetattr(f); "
                    + "tty.setraw(f); r=select.select([f],[],[],\(seconds))[0]; b=os.read(f,16) if r else b\"\"; "
                    + "termios.tcsetattr(f,termios.TCSADRAIN,o); "
                    + "print(\"VOICEMUX_\(marker)_\" + (\"OK\" if b==\(expected) else \"BAD_\"+b.hex()))'"
            )
            // Raw mode discards what arrived before it, so the key waits until Python has had time to start.
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            act()
            RunLoop.current.run(until: Date().addingTimeInterval(Double(seconds) + 0.5))
            recordLiveTmuxPaneCaptureExpectation(
                sessionName: sessionName,
                paneIndex: 1,
                marker: "VOICEMUX_\(marker)_OK",
                includingHistory: true
            )
        }

        expectBytes("SWIPE_SENDS_NOTHING", "b\"\"") {
            swipeToolbarKeys(from: keys[1], toLeft: true)
            XCTAssertTrue(waitUntilOnShownPage(keys[0]))
        }
        expectBytes("ALT_B", "b\"\\x1bb\"") {
            keys[2].tap()
            app.typeText("b")
        }
        expectBytes("SHIFT_A", "b\"A\"") {
            keys[3].tap()
            app.typeText("a")
        }
        expectBytes("ALT_RETURN", "b\"\\x1b\\r\"") {
            keys[2].tap()
            app.typeText("\n")
        }
        expectBytes("HOLD_SENDS_NOTHING", "b\"\"") {
            keys[0].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
            XCTAssertTrue(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 2))
            app.otherElements["terminal.screen"]
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .tap()
        }
    }

    func testLiveCustomizedToolbarKeysExecuteAndRetainSessionWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("toolbar-keys")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)

        let initialFirst = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(initialFirst.waitForExistence(timeout: 5))
        XCTAssertEqual(initialFirst.label, "Control")

        openHomeFromTerminal()
        app.buttons["library.settings"].tap()
        let toolbarKeys = app.buttons["settings.toolbar-keys"]
        if !toolbarKeys.waitForExistence(timeout: 1) {
            scrollSettings { toolbarKeys.exists }
        }
        XCTAssertTrue(toolbarKeys.waitForExistence(timeout: 2))
        toolbarKeys.tap()

        let firstSetting = app.buttons["settings.toolbar-keys.slot.0"]
        let secondSetting = app.buttons["settings.toolbar-keys.slot.1"]
        let thirdSetting = app.buttons["settings.toolbar-keys.slot.2"]
        firstSetting.tap()
        selectToolbarKey("Escape")
        secondSetting.tap()
        selectToolbarKey("Control")
        thirdSetting.tap()
        selectToolbarKey("Up Arrow")

        app.navigationBars["Toolbar & Composer"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        let retainedSession = app.buttons["library.active-session.show"].firstMatch
        XCTAssertTrue(retainedSession.waitForExistence(timeout: 5))
        retainedSession.tap()
        waitForLiveTerminalReady(timeout: 10)

        let escape = app.buttons["terminal.toolbar-key.0"]
        let control = app.buttons["terminal.toolbar-key.1"]
        let arrowUp = app.buttons["terminal.toolbar-key.2"]
        XCTAssertTrue(escape.waitForExistence(timeout: 5))
        XCTAssertEqual(escape.label, "Escape")
        XCTAssertEqual(control.label, "Control")
        XCTAssertEqual(arrowUp.label, "Up Arrow")

        // The harness checks these markers in the pane's scrollback after the
        // test, where the typed commands also remain, so each command builds
        // its marker at run time and its own text can't satisfy the check.
        sendTerminalCommand(
            "python3 -c 'import os,select,sys,termios,tty; f=sys.stdin.fileno(); o=termios.tcgetattr(f); tty.setraw(f); r=select.select([f],[],[],3)[0]; b=os.read(f,1) if r else b\"\"; termios.tcsetattr(f,termios.TCSADRAIN,o); print(\"VOICEMUX_LONG_PRESS_\" + (\"OK\" if not b else \"BAD\"))'"
        )
        escape.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 2))
        app.otherElements["terminal.screen"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            .tap()
        XCTAssertFalse(app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 1))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_LONG_PRESS_OK",
            includingHistory: true
        )

        sendTerminalCommand(
            "python3 -c 'import os,sys,termios,tty; f=sys.stdin.fileno(); o=termios.tcgetattr(f); tty.setraw(f, termios.TCSANOW); b=os.read(f,1); termios.tcsetattr(f,termios.TCSADRAIN,o); print(\"VOICEMUX_ESCAPE_\" + (\"OK\" if b and b[0]==27 else \"BAD\"))'"
        )
        escape.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_ESCAPE_OK",
            includingHistory: true
        )

        sendTerminalCommand("sleep 10")
        control.tap()
        waitForLiveTerminalInputReady(timeout: 10)
        app.typeText("c")
        sendTerminalCommand("echo VOICEMUX_CTRL_MOVED_\"OK\"")
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_CTRL_MOVED_OK",
            includingHistory: true
        )

        // The command prints its own run count, so only the arrow-up re-run
        // prints RUN_2. No `clear` in between: it also erases the scrollback.
        sendTerminalCommand(
            "voicemux_arrow_runs=$((voicemux_arrow_runs + 1)); echo VOICEMUX_ARROW_UP_RUN_$voicemux_arrow_runs",
            keepingInHistory: true
        )
        sendTerminalCommand("true", keepingInHistory: true)
        arrowUp.tap()
        arrowUp.tap()
        waitForLiveTerminalInputReady(timeout: 10)
        app.typeText("\n")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_ARROW_UP_RUN_2",
            includingHistory: true
        )

        sendTerminalCommand(
            "python3 -c 'import os,sys,termios,tty; f=sys.stdin.fileno(); o=termios.tcgetattr(f); tty.setraw(f, termios.TCSANOW); b=os.read(f,1); termios.tcsetattr(f,termios.TCSADRAIN,o); print(\"VOICEMUX_PLAIN_C_\" + (\"OK\" if b and b[0]==99 else \"BAD\"))'"
        )
        control.tap()
        openHomeFromTerminal()
        app.buttons["library.settings"].tap()
        let changedToolbarKeys = app.buttons["settings.toolbar-keys"]
        if !changedToolbarKeys.waitForExistence(timeout: 1) {
            scrollSettings { changedToolbarKeys.exists }
        }
        changedToolbarKeys.tap()
        app.buttons["settings.toolbar-keys.slot.1"].tap()
        selectToolbarKey("Tab")
        app.navigationBars["Toolbar & Composer"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        app.buttons["library.active-session.show"].firstMatch.tap()
        waitForLiveTerminalReady(timeout: 10)
        waitForLiveTerminalInputReady(timeout: 10)
        app.typeText("c")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_PLAIN_C_OK",
            includingHistory: true
        )
    }

    func testLiveNewSessionBackReturnsToPresentingSessionSheetWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("new-session-navigation")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
        openSessionSwitcherFromTerminal()

        let sessionSheet = app.otherElements["terminal.sessions.sheet"]
        XCTAssertTrue(sessionSheet.waitForExistence(timeout: 5))
        app.buttons["terminal.sessions.new"].tap()
        XCTAssertTrue(app.textFields["connection.session"].waitForExistence(timeout: 2))
        attachScreenshot(named: "live-new-session-in-session-sheet")

        let backButton = app.navigationBars["New Session"].buttons["Sessions"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 2))
        backButton.tap()
        XCTAssertTrue(sessionSheet.waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["terminal.sessions.new"].isHittable)
        attachScreenshot(named: "live-session-sheet-after-new-session-back")

        app.buttons["terminal.sessions.close"].tap()
        XCTAssertTrue(app.otherElements["terminal.input.ready"].waitForExistence(timeout: 2))
    }

    /// A server row swipes on both edges to glyph-only buttons that VoiceOver still names, and Home has no
    /// way to reorder servers.
    func testServerRowSwipesShowGlyphOnlyActionsAndHomeHasNoReorder() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()

        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["library.servers.edit"].exists, "Home still offers to reorder servers")

        server.swipeRight()
        let newSession = app.buttons["New Session"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 2), "no New Session on the leading edge")
        XCTAssertFalse(app.staticTexts["New Session"].exists, "the leading swipe shows its title")
        server.swipeLeft()
        XCTAssertTrue(newSession.waitForNonExistence(timeout: 2))

        server.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 2), "no Delete on the trailing edge")
        XCTAssertTrue(app.buttons["Resume"].exists, "no Resume on the trailing edge")
        XCTAssertFalse(app.staticTexts["Delete"].exists, "the trailing swipe shows its titles")
    }

    func testDeleteServerAsksFirst() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()

        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        let alert = app.alerts.firstMatch

        server.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 2), "Deleting a server should ask first.")
        XCTAssertTrue(server.exists, "The server should stay until the deletion is confirmed.")

        alert.buttons["Cancel"].tap()
        XCTAssertTrue(waitForElementToDisappear(alert, timeout: 2))
        XCTAssertTrue(server.exists, "Cancelling should keep the server.")

        server.swipeLeft()
        XCTAssertTrue(delete.waitForExistence(timeout: 2))
        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 2))
        alert.buttons["Delete"].tap()
        XCTAssertTrue(
            app.buttons["library.empty.add-server"].waitForExistence(timeout: 5),
            "Confirming should delete the only server."
        )
    }

    func testEditServerChecksSessionsAgain() {
        app.launchEnvironment.merge(
            [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_UI_TEST_TMUX_MISSING": "1",
                "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
                "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
                "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
                "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            ],
            uniquingKeysWith: { _, new in new }
        )
        app.launch()
        openFirstServerDetail()
        XCTAssertTrue(noBackendRow().waitForExistence(timeout: 5))

        let edit = app.buttons["library.server.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 2))
        edit.tap()
        XCTAssertTrue(app.textFields["connection.name"].waitForExistence(timeout: 5))
        let executable = app.textFields["connection.tmux-executable"]
        for _ in 0..<4 where !executable.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(
            executable.isHittable,
            "With tmux missing, Edit Server should open Advanced on the tmux path."
        )
        let note = app.staticTexts["connection.tmux-executable.note"]
        XCTAssertEqual(note.label, "VoiceMux couldn't find tmux on this server.")
        tapFormField(executable)
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3))
        XCTAssertTrue(waitForElementToSettle(executable))
        XCTAssertTrue(executable.isHittable, "The focused path should sit above the keyboard.")
        typeTextAndConfirm("/usr/local/bin/tmux", into: executable)
        XCTAssertTrue(
            waitForElementToDisappear(note, timeout: 2),
            "The check was of Automatic, not of the path typed, so its note goes."
        )
        app.buttons["connection.save"].tap()
        XCTAssertTrue(
            waitForElementToDisappear(app.textFields["connection.name"], timeout: 5),
            "Saving the edited server should close the form."
        )

        XCTAssertTrue(
            waitForElementToDisappear(
                app.descendants(matching: .any)["library.server.available.loading"],
                timeout: 5
            ),
            "The server page should check its sessions again after the edit."
        )
        XCTAssertTrue(
            noBackendRow().waitForExistence(timeout: 2),
            "The edited path still finds no tmux."
        )
    }

    private func noBackendRow() -> XCUIElement {
        app.descendants(matching: .any)["library.server.no-backend"]
    }

    func testLiveSessionSwitcherDiscoversAndResumesSessionsWhenConfigured() throws {
        let primarySessionName = try generatedLiveLatencySessionName("switcher-primary")
        let availableSessionName = try generatedLiveLatencySessionName("switcher-available")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(availableSessionName)
            cleanupGeneratedLiveLatencySessionIfPossible(primarySessionName)
        }

        try launchLiveSSHAppIfConfigured(
            traceRuntime: true,
            sessionNameOverride: primarySessionName
        )
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)

        sendTerminalCommand("tmux new-session -d -s \(availableSessionName)")
        hideKeyboardIfPresent()
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        openSessionSwitcherFromTerminal()

        let sessionSheet = app.otherElements["terminal.sessions.sheet"]
        XCTAssertTrue(sessionSheet.waitForExistence(timeout: 5))
        let closeButton = app.buttons["terminal.sessions.close"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
        let mediumTop = closeButton.frame.minY
        attachScreenshot(named: "live-session-switcher-medium")

        let refreshButton = app.buttons["terminal.sessions.refresh"]
        XCTAssertTrue(refreshButton.waitForExistence(timeout: 5))
        for _ in 0..<20 where !refreshButton.isEnabled {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(refreshButton.isEnabled)
        refreshButton.tap()

        let inlineAvailableRow = app.descendants(matching: .any)
            .matching(identifier: "terminal.sessions.available-session")
            .matching(NSPredicate(format: "label CONTAINS[c] %@", availableSessionName))
            .firstMatch
        let availableBrowser = app.buttons["terminal.sessions.available-browser"]
        let sessionList = app.descendants(matching: .any)["terminal.sessions.list"]
        let discoveryDeadline = Date().addingTimeInterval(15)
        while !inlineAvailableRow.exists,
              !availableBrowser.exists,
              Date() < discoveryDeadline {
            if sessionList.exists {
                sessionList.swipeUp()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(
            inlineAvailableRow.exists || availableBrowser.exists,
            "Discovered remote tmux sessions should be reachable under Available."
        )
        XCTAssertTrue(app.staticTexts["Available"].exists)
        XCTAssertTrue(app.buttons["terminal.sessions.new"].isHittable)

        if closeButton.frame.minY >= mediumTop - 100 {
            sessionSheet.swipeUp()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertLessThan(
            closeButton.frame.minY,
            mediumTop - 100,
            "Dragging upward should expand the session sheet before scrolling its list."
        )
        attachScreenshot(named: "live-session-switcher-active-and-available-large")

        let availableRow: XCUIElement
        if availableBrowser.exists {
            for _ in 0..<8 where !availableBrowser.isHittable {
                sessionList.swipeUp()
            }
            XCTAssertTrue(availableBrowser.isHittable)
            availableBrowser.tap()

            let browserView = app.descendants(matching: .any)[
                "terminal.sessions.available-browser-view"
            ]
            XCTAssertTrue(browserView.waitForExistence(timeout: 5))
            let searchField = app.searchFields.firstMatch
            XCTAssertTrue(searchField.waitForExistence(timeout: 5))
            XCTAssertLessThan(
                searchField.frame.minY,
                mediumTop - 100,
                "The Available browser should present at the large detent."
            )
            searchField.tap()
            searchField.typeText(availableSessionName)
            availableRow = app.descendants(matching: .any)
                .matching(identifier: "terminal.sessions.available-result")
                .matching(NSPredicate(format: "label CONTAINS[c] %@", availableSessionName))
                .firstMatch
            attachScreenshot(named: "live-session-switcher-available-search")
        } else {
            availableRow = inlineAvailableRow
            for _ in 0..<8 where !availableRow.exists || !availableRow.isHittable {
                sessionList.swipeUp()
            }
        }
        XCTAssertTrue(
            availableRow.waitForExistence(timeout: 10) && availableRow.isHittable,
            "The specifically generated tmux session should be reachable under Available."
        )
        availableRow.tap()
        XCTAssertFalse(
            app.otherElements["terminal.sessions.sheet"].waitForExistence(timeout: 1)
        )
        waitForLiveTerminalReady(timeout: 60)

        openSessionSwitcherFromTerminal()
        let availableActiveRow = app.descendants(matching: .any)
            .matching(identifier: "terminal.sessions.active-session")
            .matching(NSPredicate(format: "label CONTAINS[c] %@", availableSessionName))
            .firstMatch
        XCTAssertTrue(
            availableActiveRow.waitForExistence(timeout: 10),
            "The discovered session should move to Active after resuming."
        )

        let primaryRecentRow = disconnectActiveSessionFromSwitcher(named: primarySessionName)
        primaryRecentRow.tap()
        XCTAssertFalse(
            app.otherElements["terminal.sessions.sheet"].waitForExistence(timeout: 1)
        )
        waitForLiveTerminalReady(timeout: 60)

        openSessionSwitcherFromTerminal()
        let resumedActiveRow = app.descendants(matching: .any)
            .matching(identifier: "terminal.sessions.active-session")
            .matching(NSPredicate(format: "label CONTAINS[c] %@", primarySessionName))
            .firstMatch
        XCTAssertTrue(resumedActiveRow.waitForExistence(timeout: 10))
        XCTAssertFalse(primaryRecentRow.exists)
        attachScreenshot(named: "live-session-switcher-discovered-and-recent-resumed")
        app.buttons["terminal.sessions.close"].tap()
    }

    private func waitForValue(_ value: String, of element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.value as? String == value { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func waitForLabel(of element: XCUIElement, _ label: String, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    func testLiveSSHKeyboardResizeTraceWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("keyboard")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()

        waitForLiveTerminalReady(timeout: 60)

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        terminal.tap()
        XCTAssertNotNil(
            waitForKeyboardPresence(true, label: "terminal tap show")
        )

        waitForLiveTerminalInputReady(timeout: 10)
        app.typeText(
            " for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do echo VOICEMUX_KEYBOARD_RESIZE_RENDER_$n ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789; done\r"
        )
        assertLiveTerminalScreenshotContainsRenderedContent()

        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        keyboard.tap()
        XCTAssertNotNil(
            waitForKeyboardPresence(false, label: "system hide")
        )

        keyboard.tap()
        XCTAssertNotNil(
            waitForKeyboardPresence(true, label: "second system show")
        )
    }

    func testLiveLatencyProfileRealRuntimeWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("profile")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)

        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let marker = "__VOICEMUX_LATENCY_UIKEY\(UUID().uuidString.prefix(8).uppercased())__"
        sendTerminalCommand("echo \(marker)")
        assertLiveTerminalScreenshotContainsRenderedContent()

        let windows = app.buttons["terminal.windows"]
        XCTAssertTrue(windows.waitForExistence(timeout: 10))
        windows.tap()
        let newWindow = app.buttons["New Window"]
        XCTAssertTrue(newWindow.waitForExistence(timeout: 8))
        newWindow.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(5))

        let panes = app.buttons["terminal.panes"]
        XCTAssertTrue(panes.waitForExistence(timeout: 10))
        panes.tap()
        let split = app.buttons["terminal.pane.split.right"]
        XCTAssertTrue(split.waitForExistence(timeout: 8))
        split.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(5))
    }

    func testLiveAgentTUIPaneSwitchProfileWhenConfigured() throws {
        let sessionName = try liveAgentTUISessionName()
        let switchCountValue = liveCleanupHarnessOverride("VOICEMUX_PROFILE_PANE_SWITCH_COUNT") ?? "24"
        guard let switchCount = Int(switchCountValue), (1...1_000).contains(switchCount) else {
            throw LiveSSHCleanupHarnessError(
                description: "VOICEMUX_PROFILE_PANE_SWITCH_COUNT must be an integer from 1 through 1000; got \(switchCountValue)."
            )
        }
        print("VoiceMux profile switch_count=\(switchCount)")
        app.launchEnvironment["GHOSTTY_TRACE_FRAME_COMPLETION"] = "1"
        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)

        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        let paneTiles = panePickerTiles()
        let firstPaneTile = paneTiles[0]
        let secondPaneTile = paneTiles[1]
        assertPaneTopology(paneCount: 2)
        let selectedPaneTiles = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "terminal.pane.tile."))
            .matching(NSPredicate(format: "selected == true"))
        XCTAssertEqual(
            selectedPaneTiles.count,
            1,
            "Exactly one profiling pane must be active."
        )
        let selectedPaneIdentifier = selectedPaneTiles.element(boundBy: 0).identifier
        var targetIndex = firstPaneTile.identifier == selectedPaneIdentifier ? 1 : 0
        dismissTopSheetIfPresent()

        for _ in 0..<switchCount {
            openPanesSheet()
            XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
            panePickerTiles()[targetIndex].tap()
            RunLoop.current.run(until: Date().addingTimeInterval(0.35))
            targetIndex = targetIndex == 0 ? 1 : 0
        }

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        assertPaneTopology(paneCount: 2)
        dismissTopSheetIfPresent()

        XCTAssertFalse(app.staticTexts["terminal.status.failed"].exists)
        assertLiveTerminalScreenshotContainsRenderedContent(minNonBackgroundPixels: 30_000)
    }

    /// Deliberately synthetic scrollback/throughput stress. This proves lossless
    /// high-volume output handling; it is not a representative agent-TUI
    /// rendering or pane-switch benchmark. Use the gated agent-TUI profile for
    /// Codex/Claude performance conclusions.
    func testLiveHighOutputRuntimeWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("flow")
        let doneMarker = "VOICEMUX_FLOW_DONE_\(UUID().uuidString.prefix(8).uppercased())"
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)

        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))

        let payload = String(repeating: "x", count: 80)
        sendTerminalCommand(
            "clear; i=0; while [ $i -lt 5000 ]; do printf 'VOICEMUX_FLOW_%05d \(payload)\\n' $i; i=$((i+1)); done; echo \(doneMarker)"
        )

        RunLoop.current.run(until: Date().addingTimeInterval(10))
        assertLiveTerminalScreenshotContainsRenderedContent(minNonBackgroundPixels: 30_000)

        XCTAssertFalse(app.staticTexts["terminal.status.failed"].exists)
        XCTAssertTrue(app.otherElements["terminal.screen"].exists || app.staticTexts["terminal.screen"].exists)
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: doneMarker
        )

        let panes = app.buttons["terminal.panes"]
        XCTAssertTrue(panes.waitForExistence(timeout: 10))
        panes.tap()
        XCTAssertTrue(app.buttons["terminal.pane.split.right"].waitForExistence(timeout: 8))
        dismissTopSheetIfPresent()

        let windows = app.buttons["terminal.windows"]
        XCTAssertTrue(windows.waitForExistence(timeout: 10))
        windows.tap()
        XCTAssertTrue(app.buttons["New Window"].waitForExistence(timeout: 8))
        dismissTopSheetIfPresent()

        openHomeFromTerminal()
        XCTAssertTrue(activeSessionRows.firstMatch.waitForExistence(timeout: 5))
    }

    func testLiveSSHSelectionSheetsRenderPaneTopologyAndWindowPreviewsWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("preview")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        sendTerminalCommand(
            "i=0; while [ $i -lt 80 ]; do printf 'VOICEMUX_PREVIEW_WINDOW1_%03d alpha beta gamma delta\\n' $i; i=$((i+1)); done"
        )

        openPanesSheet()
        tapPickerButton(identifier: "terminal.pane.split.right", fallbackLabel: "Split right")
        waitForLiveTerminalReady(timeout: 30)

        sendTerminalCommand(
            "i=0; while [ $i -lt 80 ]; do printf 'VOICEMUX_PREVIEW_PANE2_%03d one two three four\\n' $i; i=$((i+1)); done"
        )

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        assertPaneTopology(paneCount: 2, attachmentName: "pane-topology")
        dismissTopSheetIfPresent()

        openWindowsSheet()
        tapPickerButton(identifier: "terminal.window.new", fallbackLabel: "New Window")
        waitForLiveTerminalReady(timeout: 30)

        sendTerminalCommand(
            "i=0; while [ $i -lt 80 ]; do printf 'VOICEMUX_PREVIEW_WINDOW2_%03d red green blue yellow\\n' $i; i=$((i+1)); done"
        )

        openWindowsSheet()
        XCTAssertTrue(app.buttons["terminal.window.tile.1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["terminal.window.tile.2"].waitForExistence(timeout: 10))
        assertPreviewTilesContainRenderedImages(
            tiles: [
                app.buttons["terminal.window.tile.1"],
                app.buttons["terminal.window.tile.2"],
            ],
            attachmentName: "window-previews"
        )
    }

    func testLiveTerminalScrollbackGestureWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("scroll")
        let doneMarker = "VOICEMUX_SCROLLBACK_DONE_\(UUID().uuidString.prefix(8).uppercased())"
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        sendTerminalCommand(
            "clear; i=0; while [ $i -lt 220 ]; do echo VOICEMUX_SCROLLBACK_${i}_ABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789; i=$((i+1)); done; echo \(doneMarker)"
        )
        hideKeyboardIfPresent()
        guard let before = waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 30_000,
            attachmentName: "live-terminal-scrollback-before"
        ) else {
            return
        }

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.swipeDown(velocity: .slow)
        terminal.swipeDown(velocity: .slow)
        guard let after = waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 30_000,
            attachmentName: "live-terminal-scrollback-after"
        ) else {
            return
        }

        let changedPixels = liveTerminalPixelDifference(before: before, after: after)
        XCTAssertNotNil(changedPixels)
        XCTAssertGreaterThan(
            changedPixels ?? 0,
            8_000,
            "Scrollback swipe should visibly move terminal content."
        )
        let bottomContentRatio = liveTerminalBottomContentRatio(screenshot: after)
        XCTAssertNotNil(bottomContentRatio)
        XCTAssertGreaterThan(
            bottomContentRatio ?? 0,
            0.005,
            "Fractional scroll rendering should not clip the terminal to a shorter, stale grid."
        )
    }

    func testLiveMouseReportScrollTraceWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("mousescroll")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        // A full-screen app with mouse reporting enabled (the opencode
        // scroll case): wheel gestures forward to the app instead of
        // scrolling local scrollback.
        sendTerminalCommand(
            "seq -f 'VOICEMUX_MOUSE_LINE_%g' 300 > /tmp/voicemux-scroll.txt; vim --clean -n -c 'set mouse=a' /tmp/voicemux-scroll.txt"
        )
        hideKeyboardIfPresent()
        guard let before = waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 30_000,
            attachmentName: "live-terminal-mousescroll-before"
        ) else {
            return
        }

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.swipeUp(velocity: .slow)
        terminal.swipeUp(velocity: .fast)
        terminal.swipeDown(velocity: .slow)
        guard let after = waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 30_000,
            attachmentName: "live-terminal-mousescroll-after"
        ) else {
            return
        }

        let changedPixels = liveTerminalPixelDifference(before: before, after: after)
        XCTAssertNotNil(changedPixels)
        XCTAssertGreaterThan(
            changedPixels ?? 0,
            8_000,
            "Mouse-report swipe should move content inside the full-screen app."
        )
    }

    func testLiveAltScreenCursorScrollWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("altscroll")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        // A full-screen app WITHOUT mouse reporting (less): scrolling
        // takes the alt-screen-cursor route, where the engine converts
        // wheel deltas to cursor keys. Physics momentum applies there
        // exactly as on the mouse-report route.
        sendTerminalCommand(
            "seq -f 'VOICEMUX_ALT_LINE_%g' 400 > /tmp/voicemux-altscroll.txt; less /tmp/voicemux-altscroll.txt"
        )
        hideKeyboardIfPresent()
        guard let before = waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 30_000,
            attachmentName: "live-terminal-altscroll-before"
        ) else {
            return
        }

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        // Five fast flicks in a row. XCUITest waits for each deceleration
        // to end before the next swipe.
        terminal.swipeUp(velocity: .fast)
        terminal.swipeUp(velocity: .fast)
        terminal.swipeUp(velocity: .fast)
        terminal.swipeUp(velocity: .fast)
        terminal.swipeUp(velocity: .fast)
        guard let after = waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 30_000,
            attachmentName: "live-terminal-altscroll-after"
        ) else {
            return
        }

        let changedPixels = liveTerminalPixelDifference(before: before, after: after)
        XCTAssertNotNil(changedPixels)
        XCTAssertGreaterThan(
            changedPixels ?? 0,
            8_000,
            "Alt-screen-cursor swipe should scroll the pager via cursor keys."
        )
    }

    func testLiveSSHTmuxActionCycleWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("action")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        openWindowsSheet()
        tapPickerButton(identifier: "terminal.window.new", fallbackLabel: "New Window")
        waitForLiveTerminalReady(timeout: 30)

        openWindowsSheet()
        XCTAssertTrue(app.buttons["terminal.window.tile.1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["terminal.window.tile.2"].waitForExistence(timeout: 10))
        tapPickerButton(identifier: "terminal.window.tile.1", fallbackLabel: "Window 1 of 2")
        waitForLiveTerminalReady(timeout: 30)

        openWindowsSheet()
        tapPickerButton(identifier: "terminal.window.tile.2", fallbackLabel: "Window 2 of 2")
        waitForLiveTerminalReady(timeout: 30)

        // A preview fills its tile and is drawn past its sides; the tile beside the window on screen still
        // takes the touches on its own right edge.
        let windows = app.buttons.matching(identifier: "terminal.windows").firstMatch
        openWindowsSheet()
        XCTAssertTrue(waitForValue("Preview ready", of: app.buttons["terminal.window.tile.2"], timeout: 10))
        app.buttons["terminal.window.tile.1"].coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(waitForLabel(of: windows, "Window 1 of 2", timeout: 10), "A tap on tile 1's right edge didn't go to window 1.")
        waitForLiveTerminalReady(timeout: 30)
        openWindowsSheet()
        tapPickerButton(identifier: "terminal.window.tile.2", fallbackLabel: "Window 2 of 2")
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        tapPickerButton(identifier: "terminal.pane.split.right", fallbackLabel: "Split right")
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        panePickerTiles()[0].tap()
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        panePickerTiles()[1].tap()
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        let removedPaneIdentifier = panePickerTiles()[1].identifier
        removePanePickerItem(app.buttons[removedPaneIdentifier])
        XCTAssertTrue(
            waitForElementToDisappear(app.buttons[removedPaneIdentifier], timeout: 10),
            "The requested pane should disappear from the picker."
        )
        XCTAssertTrue(
            waitForPanePickerTileCount(1, timeout: 10),
            "The removed pane should disappear from the picker."
        )
        dismissTopSheetIfPresent()
        waitForLiveTerminalReady(timeout: 30)

        openWindowsSheet()
        removePickerItem(
            tileIdentifier: "terminal.window.tile.2",
            actionIdentifier: "terminal.window.remove.2",
            actionLabel: "Close",
            confirmIdentifier: "terminal.window.remove.confirm.2",
            confirmLabel: "Close Window 2"
        )
        XCTAssertTrue(
            waitForElementToDisappear(app.buttons["terminal.window.tile.2"], timeout: 10),
            "Window 2 should disappear after removal."
        )
        dismissTopSheetIfPresent()
        waitForLiveTerminalReady(timeout: 30)

        let marker = "VOICEMUX_ACTION_CYCLE_RENDER_\(UUID().uuidString.prefix(8).uppercased())"
        sendTerminalCommand("printf '\(marker)\\n'")
        hideKeyboardIfPresent()
        assertLiveTerminalScreenshotContainsRenderedContent(minNonBackgroundPixels: 2_500)

        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))

        openHomeFromTerminal()
        XCTAssertTrue(activeSessionRows.firstMatch.waitForExistence(timeout: 5))
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
    }

    func testLiveComposerTypingPerfWhenConfigured() throws {
        // It starts the submitted line, so it starts with a space, as typed commands do, to stay out of the history.
        let transcript = " Profile the composer hypothesis path"
        // Enables the body-eval probe and its accessibility marker without
        // VOICEMUX_UI_TESTING, which would swap in the fake UI-testing
        // transport and break the live SSH connection.
        app.launchEnvironment["VOICEMUX_TRACE_COMPOSER_PERF"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = transcript
        let sessionName = try generatedLiveLatencySessionName("composer")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 10))
        composerToggle.tap()
        XCTAssertTrue(app.otherElements["terminal.composer.bounds"].waitForExistence(timeout: 5))

        // The marker lives in the composer bar, which re-renders on every
        // keystroke even when the screen body does not.
        let probe = app.otherElements["terminal.composer.perf"]
        XCTAssertTrue(probe.waitForExistence(timeout: 5))

        // Dictation hypothesis path: the debug backend emits one audio level
        // per meter bar, then one hypothesis that writes the draft. Screen body
        // evals in this window show how much of dictation invalidates the whole
        // screen.
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        settleComposerPerfProbe()
        guard let beforeDictation = bodyEvalProbeMetrics(probe) else {
            XCTFail("Body eval probe unreadable before dictation")
            return
        }
        mic.tap()
        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        stop.tap()

        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let transcriptDeadline = Date().addingTimeInterval(6)
        while Date() < transcriptDeadline, (field.value as? String) != transcript {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertEqual(field.value as? String, transcript)
        settleComposerPerfProbe()
        guard let afterDictation = bodyEvalProbeMetrics(probe) else {
            XCTFail("Body eval probe unreadable after dictation")
            return
        }

        // Typing path: every keystroke goes through the composer draft
        // binding. The typed tail also builds the command submitted below.
        // Tapping the field places the caret where the tap lands (a center
        // tap put it before the transcript), so tap past the transcript's end
        // to append to it.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        settleComposerPerfProbe()
        guard let beforeTyping = bodyEvalProbeMetrics(probe) else {
            XCTFail("Body eval probe unreadable before typing")
            return
        }
        let token = "VOICEMUX-CPERF-\(UUID().uuidString.prefix(8).uppercased())"
        let typed = " ; printf %s \(token) | rev"
        field.typeText(typed)
        settleComposerPerfProbe()
        guard let afterTyping = bodyEvalProbeMetrics(probe) else {
            XCTFail("Body eval probe unreadable after typing")
            return
        }

        // Submit to the real tmux session; success clears the draft and
        // restores the placeholder. The reversed token only appears in the
        // pane when the pasted command actually executed remotely.
        let send = app.buttons["terminal.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        let placeholder = app.staticTexts["terminal.composer.placeholder"]
        let submitStart = Date()
        send.tap()
        let submitDeadline = Date().addingTimeInterval(20)
        while Date() < submitDeadline, !placeholder.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(
            placeholder.exists,
            "Composer draft should clear after a successful live submit."
        )
        let submitMs = Date().timeIntervalSince(submitStart) * 1000

        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: String(token.reversed())
        )

        let typedCount = typed.count
        let dictationEvals = probeDelta(afterDictation.evals, beforeDictation.evals, "dictation evals")
        let dictationBarEvals = probeDelta(afterDictation.barEvals, beforeDictation.barEvals, "dictation bar evals")
        let dictationPasses = probeDelta(afterDictation.passes, beforeDictation.passes, "dictation passes")
        let dictationPassMs = afterDictation.passMs - beforeDictation.passMs
        let typingEvals = probeDelta(afterTyping.evals, beforeTyping.evals, "typing evals")
        let typingBarEvals = probeDelta(afterTyping.barEvals, beforeTyping.barEvals, "typing bar evals")
        let typingPasses = probeDelta(afterTyping.passes, beforeTyping.passes, "typing passes")
        let typingPassMs = afterTyping.passMs - beforeTyping.passMs
        let summary = """
        VOICEMUX_COMPOSER_PERF typing chars=\(typedCount) screenEvals=\(typingEvals) \
        screenEvalsPerKey=\(String(format: "%.2f", Double(typingEvals) / Double(typedCount))) \
        barEvals=\(typingBarEvals) \
        barEvalsPerKey=\(String(format: "%.2f", Double(typingBarEvals) / Double(typedCount))) \
        passes=\(typingPasses) passMs=\(String(format: "%.3f", typingPassMs)) \
        passMsPerKey=\(String(format: "%.3f", typingPassMs / Double(typedCount)))
        VOICEMUX_COMPOSER_PERF dictation screenEvals=\(dictationEvals) \
        barEvals=\(dictationBarEvals) passes=\(dictationPasses) \
        passMs=\(String(format: "%.3f", dictationPassMs))
        VOICEMUX_COMPOSER_PERF submit elapsedMs=\(String(format: "%.0f", submitMs))
        """
        NSLog("%@", summary)
        let attachment = XCTAttachment(string: summary)
        attachment.name = "composer-perf-metrics"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func probeDelta(_ after: UInt64, _ before: UInt64, _ label: String) -> UInt64 {
        guard after >= before else {
            XCTFail("Probe counter \(label) went backwards (\(before) → \(after))")
            return 0
        }
        return after - before
    }

    private struct ComposerBodyEvalProbeMetrics {
        let evals: UInt64
        let barEvals: UInt64
        let passes: UInt64
        let passMs: Double
    }

    private func bodyEvalProbeMetrics(_ marker: XCUIElement) -> ComposerBodyEvalProbeMetrics? {
        guard marker.exists, let raw = marker.value as? String else { return nil }
        var fields: [String: String] = [:]
        for field in raw.split(separator: ";") {
            let parts = field.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            fields[String(parts[0])] = String(parts[1])
        }
        guard let evals = fields["evals"].flatMap({ UInt64($0) }),
              let passes = fields["passes"].flatMap({ UInt64($0) }),
              let passMs = fields["passMs"].flatMap({ Double($0) }) else {
            return nil
        }
        return ComposerBodyEvalProbeMetrics(
            evals: evals,
            barEvals: fields["barEvals"].flatMap({ UInt64($0) }) ?? 0,
            passes: passes,
            passMs: passMs
        )
    }

    private func settleComposerPerfProbe() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    func testLiveSSHStackPaneCreatesExactlyOneRemotePaneWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("stack")
        let marker = "VOICEMUX_STACK_PANE2_\(UUID().uuidString.prefix(8).uppercased())"
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(1, timeout: 10))

        tapPickerButton(identifier: "terminal.pane.split.down", fallbackLabel: "Split down")
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))

        panePickerTiles()[1].tap()
        waitForLiveTerminalReady(timeout: 30)
        sendTerminalCommand("printf '\(marker)\\n'")
        hideKeyboardIfPresent()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        recordLiveTmuxPaneCountExpectation(sessionName: sessionName, expectedCount: 2)
        recordLiveTmuxPaneCaptureExpectation(sessionName: sessionName, paneIndex: 2, marker: marker)
    }

    func testLiveDenseWindowPickerReachabilityWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("dense-windows")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        sendTerminalCommand(
            "i=2; while [ $i -le 10 ]; do tmux new-window -d -n voicemuxw$i; i=$((i+1)); done; printf 'VOICEMUX_DENSE_WINDOWS_READY\\n'"
        )
        hideKeyboardIfPresent()

        openWindowsSheet()
        let window10 = waitForHittablePickerButton(
            identifier: "terminal.window.tile.10",
            fallbackLabel: "Window 10 of 10",
            timeout: 30
        )
        XCTAssertNotNil(window10, "Window 10 should be reachable in the iPhone window picker.")

        let newWindow = waitForHittablePickerButton(
            identifier: "terminal.window.new",
            fallbackLabel: "New Window",
            timeout: 10
        )
        XCTAssertNotNil(newWindow, "New Window should remain reachable after scrolling dense windows.")

        window10?.tap()
        waitForLiveTerminalReady(timeout: 30)
        let marker = "VOICEMUX_DENSE_WINDOW_10_SELECTED_\(UUID().uuidString.prefix(8).uppercased())"
        sendTerminalCommand("printf '\(marker)\\n'")
        hideKeyboardIfPresent()
        assertLiveTerminalScreenshotContainsRenderedContent(minNonBackgroundPixels: 2_500)

        recordLiveTmuxWindowCountExpectation(sessionName: sessionName, expectedCount: 10)
        recordLiveTmuxWindowCaptureExpectation(sessionName: sessionName, windowIndex: 10, marker: marker)
    }

    func testLiveWindowNamesAndRenameWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("window-names")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        sendTerminalCommand(
            "tmux rename-window 'editor workspace'; tmux new-window -d -n 'build logs'"
        )
        hideKeyboardIfPresent()

        openWindowsSheet()
        let firstWindow = app.buttons["terminal.window.tile.1"]
        let secondWindow = app.buttons["terminal.window.tile.2"]
        XCTAssertTrue(firstWindow.waitForExistence(timeout: 10))
        XCTAssertTrue(secondWindow.waitForExistence(timeout: 10))
        wait(
            for: [
                expectation(
                    for: NSPredicate(format: "label CONTAINS %@", "editor workspace"),
                    evaluatedWith: firstWindow
                ),
                expectation(
                    for: NSPredicate(format: "label CONTAINS %@", "build logs"),
                    evaluatedWith: secondWindow
                ),
            ],
            timeout: 20
        )
        attach(name: "live-window-names-initial")

        dismissTopSheetIfPresent()
        waitForLiveTerminalReady(timeout: 30)
        sendTerminalCommand("tmux rename-window 'déploy-漢字'")
        hideKeyboardIfPresent()

        openWindowsSheet()
        let renamedWindow = app.buttons["terminal.window.tile.1"]
        XCTAssertTrue(renamedWindow.waitForExistence(timeout: 10))
        wait(
            for: [
                expectation(
                    for: NSPredicate(format: "label CONTAINS %@", "déploy-漢字"),
                    evaluatedWith: renamedWindow
                ),
            ],
            timeout: 20
        )
        XCTAssertTrue(
            app.buttons["terminal.window.tile.2"].label.contains("build logs"),
            "Renaming one window should preserve the other window's name."
        )
        attach(name: "live-window-name-unicode-renamed")

        recordLiveTmuxWindowCountExpectation(sessionName: sessionName, expectedCount: 2)
    }

    func testLiveDenseMixedTopologySelectsDeepPaneWhenConfigured() throws {
        try requireLivePreparedFixture("dense-mixed")

        let sessionName = try generatedLiveLatencySessionName("dense-mixed")
        let marker = "RDX10P4OK"
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        openWindowsSheet()
        let window10 = waitForHittablePickerButton(
            identifier: "terminal.window.tile.10",
            fallbackLabel: "Window 10 of 10",
            timeout: 30
        )
        XCTAssertNotNil(window10, "Window 10 should be reachable in the mixed dense topology.")

        window10?.tap()
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(4, timeout: 20))
        assertPaneTopology(paneCount: 4, attachmentName: "dense-pane-topology")
        let pane4 = panePickerTiles()[3]

        pane4.tap()
        waitForLiveTerminalReady(timeout: 30)
        sendTerminalCommand("printf '\(marker)\\n'")
        hideKeyboardIfPresent()
        assertLiveTerminalScreenshotContainsRenderedContent(minNonBackgroundPixels: 2_500)

        recordLiveTmuxWindowCountExpectation(sessionName: sessionName, expectedCount: 10)
        recordLiveTmuxPaneCountExpectation(sessionName: sessionName, expectedCount: 15)
        recordLiveTmuxWindowPaneCountExpectation(sessionName: sessionName, windowIndex: 10, expectedCount: 4)
        recordLiveTmuxWindowPaneCaptureExpectation(
            sessionName: sessionName,
            windowIndex: 10,
            paneIndex: 4,
            marker: marker
        )
    }

    func testLiveSSHBackgroundForegroundRetainsTerminalWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("foreground")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        openPanesSheet()
        tapPickerButton(identifier: "terminal.pane.split.right", fallbackLabel: "Split right")
        waitForLiveTerminalReady(timeout: 30)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        panePickerTiles()[0].tap()
        waitForLiveTerminalReady(timeout: 30)

        sendTerminalCommand("echo VOICEMUX_FOREGROUND_BEFORE")
        backgroundAndReactivateApp(backgroundDuration: 4)
        waitForLiveTerminalReady(timeout: 60)
        XCTAssertFalse(app.staticTexts["terminal.status.failed"].exists)

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        panePickerTiles()[1].tap()
        waitForLiveTerminalReady(timeout: 30)
        sendTerminalCommand("echo VOICEMUX_FOREGROUND_AFTER")

        openPanesSheet()
        XCTAssertTrue(waitForPanePickerTileCount(2, timeout: 10))
        let removedPaneIdentifier = panePickerTiles()[1].identifier
        removePanePickerItem(app.buttons[removedPaneIdentifier])
        XCTAssertTrue(
            waitForElementToDisappear(app.buttons[removedPaneIdentifier], timeout: 10),
            "The requested pane should disappear after foreground restoration."
        )
        XCTAssertTrue(
            waitForPanePickerTileCount(1, timeout: 10),
            "The removed pane should disappear after foreground restoration."
        )
        dismissTopSheetIfPresent()
        waitForLiveTerminalReady(timeout: 30)

        openHomeFromTerminal()
        XCTAssertTrue(activeSessionRows.firstMatch.waitForExistence(timeout: 5))
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 60)
    }

    func testLiveTerminalSelectionCopyWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("copy")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let marker = "VOICEMUX_COPY_TOKEN_\(UUID().uuidString.prefix(8).uppercased())"
        UIPasteboard.general.string = "VOICEMUX_COPY_SENTINEL"
        sendTerminalCommand("clear; printf '\(marker) alpha beta gamma\\n'")
        hideKeyboardIfPresent()

        guard waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 1_000,
            attachmentName: "live-terminal-stationary-selection-ready"
        ) != nil else {
            return
        }

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.02))
            .press(forDuration: 0.70)

        let copy = waitForCopyMenuItem(timeout: 5)
        copy.tap()
        XCTAssertEqual(
            pasteIntoEmptyComposer(),
            marker,
            "Stationary terminal word selection should copy exactly the selected marker."
        )
        clearAndCloseComposer()

        let link = "http://localhost:3000/dashboard"
        UIPasteboard.general.string = "VOICEMUX_LINK_COPY_SENTINEL"
        sendTerminalCommand("clear; printf '\(link)\\n'")
        hideKeyboardIfPresent()

        guard waitForStableLiveTerminalScreenshot(
            minNonBackgroundPixels: 1_000,
            attachmentName: "live-terminal-exact-link-selection-ready"
        ) != nil else {
            return
        }

        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.02))
            .press(forDuration: 0.70)

        let linkCopy = waitForCopyMenuItem(timeout: 5)
        attach(name: "live-terminal-exact-link-selected")
        linkCopy.tap()
        XCTAssertEqual(
            pasteIntoEmptyComposer(),
            link,
            "Stationary terminal link selection should copy the entire URL exactly."
        )
    }

    /// Swipes the preview sheet away by its header, as a person closes it; returns the header to wait on.
    private func swipePreviewSheetDown(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The preview sheet should be up.", file: file, line: line)
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 600)))
        return title
    }

    /// The preview drawer moves only from its top bar: a drag down or up inside what it shows (a page that scrolls,
    /// or has its own drawer) is the content's, and the drawer stays at its height; the same drags on the title row
    /// grow it and then close it.
    @MainActor
    func testOnlyThePreviewsTopBarMovesTheDrawer() throws {
        let terminal = try launchWithAWrappedPath(wrapsItself: false)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no preview opened")
        let content = elementWithIdentifier("terminal.preview.content")
        XCTAssertTrue(content.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let top = title.frame.minY
        XCTAssertGreaterThan(top, terminal.frame.height * 0.3, "The drawer opens at half height.")

        let middle = content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 400)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(title.exists, "a drag down inside the content closed the drawer")
        XCTAssertEqual(title.frame.minY, top, accuracy: 2, "a drag down inside the content moved the drawer")
        attach(app.screenshot(), named: "after-a-drag-down-in-the-content")

        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -300)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(title.frame.minY, top, accuracy: 2, "a drag up inside the content grew the drawer")

        let bar = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bar.press(forDuration: 0.05, thenDragTo: bar.withOffset(CGVector(dx: 0, dy: -400)))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertLessThan(title.frame.minY, top - 100, "a drag up on the title row didn't grow the drawer")
        attach(app.screenshot(), named: "grown-from-the-title-row")
        // A long drag down on the title row closes it, from full height in one drag or two.
        if !waitForElementToDisappear(swipePreviewSheetDown(), timeout: 3) { _ = swipePreviewSheetDown() }
        XCTAssertTrue(waitForElementToDisappear(title, timeout: 5), "the title row didn't close the drawer")
    }

    /// A drag inside a preview long enough to scroll scrolls it, and the drawer keeps its height: up moves the page
    /// on, down takes it back to its top and, once there, stops rather than pulling the drawer down.
    @MainActor
    func testADragInsideALongPreviewScrollsThePageNotTheDrawer() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_PREVIEW_STUB_LINES"] = "120"
        let terminal = try launchWithAWrappedPath(wrapsItself: false)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no preview opened")
        let content = elementWithIdentifier("terminal.preview.content")
        let firstLine = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'stand-in line 001'")).firstMatch
        XCTAssertTrue(firstLine.waitForExistence(timeout: 5), "the long preview didn't load")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let top = title.frame.minY
        let firstLineTop = firstLine.frame.minY
        XCTAssertTrue(content.frame.contains(CGPoint(x: firstLine.frame.midX, y: firstLine.frame.midY)))

        let middle = content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -250)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(title.frame.minY, top, accuracy: 2, "a drag up inside the page moved the drawer")
        XCTAssertLessThan(firstLine.frame.minY, firstLineTop - 100, "a drag up inside the page didn't scroll it")
        attach(app.screenshot(), named: "scrolled-on")

        // Back to the top and on past it in one drag, then again from the top.
        let upper = content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        for drag in 0..<2 {
            upper.press(forDuration: 0.05, thenDragTo: upper.withOffset(CGVector(dx: 0, dy: 450)))
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            XCTAssertTrue(title.exists, "drag \(drag) down inside the page closed the drawer")
            XCTAssertEqual(title.frame.minY, top, accuracy: 2, "drag \(drag) down inside the page moved the drawer")
            XCTAssertEqual(firstLine.frame.minY, firstLineTop, accuracy: 2, "drag \(drag) didn't leave the page at its top")
        }
        attach(app.screenshot(), named: "back-at-the-top")
    }

    /// A path that wraps across rows opens whole, whichever row a tap lands on: wrapped by the terminal
    /// (the rows carry its wrap flag) or broken into rows by the program itself, as Ink does.
    @MainActor
    func testATapOnAPathTheTerminalWrappedPreviewsTheWholePath() throws {
        try assertATapOnAWrappedPathPreviewsTheWholePath(wrapsItself: false)
    }

    @MainActor
    func testATapOnAPathTheProgramWrappedPreviewsTheWholePath() throws {
        try assertATapOnAWrappedPathPreviewsTheWholePath(wrapsItself: true)
    }

    /// A `~/` path Claude Code wrapped, ending a sentence, opens whole in the home directory from either row: the
    /// second row's part alone once opened in the pane's current directory.
    @MainActor
    func testATapOnEitherRowOfAWrappedHomePathOpensAllOfIt() throws {
        let terminal = try launchWithAWrappedPath(
            wrapsItself: true, text: "~/Development/scratch/voicemux-mocks/window-agent-dot/mock.png."
        )
        attach(app.screenshot(), named: "wrapped-home-path")
        // Copies two rows each: taps a row apart land on both rows.
        for dy in [0.22, 0.245, 0.27, 0.295] {
            terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: dy)).tap()
            let title = elementWithIdentifier("terminal.preview.title")
            XCTAssertTrue(title.waitForExistence(timeout: 5), "no preview opened for a tap at \(dy)")
            XCTAssertTrue(title.label.contains("mock.png"), "a tap at \(dy) opened \(title.label)")
            XCTAssertTrue(
                title.label.contains("~/Development/scratch/voicemux-mocks/window-agent-dot"),
                "a tap at \(dy) opened \(title.label)"
            )
            attach(app.screenshot(), named: "home-path-\(dy)")
            XCTAssertTrue(waitForElementToDisappear(swipePreviewSheetDown(), timeout: 5))
        }
    }

    /// A pane whose kitty picture never arrived (tmux paused it during the upload and the recapture brought back
    /// only the placeholder cells) shows nothing over the blank cells, as with no picture, and logs it instead.
    @MainActor
    func testAPictureThatNeverArrivedIsLoggedNotShown() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"] = "23"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        XCTAssertTrue(waitForMissingPictureLogs(atLeast: 1), "the lost picture wasn't logged")
        attach(app.screenshot(), named: "picture-not-received")
        XCTAssertEqual(missingPictureMarks().count, 0, "a mark was drawn over the lost picture's cells")
    }

    /// A connection lost under a pane with a picture tmux never kept: the reconnected pane logs the lost picture
    /// again (cut 15's reconnect, now with no mark drawn), and still shows nothing over its cells.
    @MainActor
    func testALostPictureIsLoggedAgainAfterTheConnectionDrops() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"] = "23"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "40"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "10"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        XCTAssertTrue(waitForMissingPictureLogs(atLeast: 1), "the lost picture wasn't logged before the drop")
        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        let before = missingPictureLogLines().count
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        let kept = app.descendants(matching: .any)["terminal.reconnect.kept"].firstMatch
        XCTAssertTrue(kept.waitForNonExistence(timeout: 30), "the last screen was kept for good")
        XCTAssertTrue(
            waitForMissingPictureLogs(atLeast: before + 1),
            "the reconnected pane's lost picture wasn't logged again"
        )
        attach(app.screenshot(), named: "reconnected")
        XCTAssertEqual(missingPictureMarks().count, 0, "a mark was drawn over the lost picture's cells")
    }

    /// A picture that did arrive comes back after the connection drops and the session reconnects by itself: tmux
    /// keeps none of it, so the new client takes the upload the old one kept, and the picture is never missing.
    @MainActor
    func testAPictureComesBackAfterTheConnectionDrops() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "10"
        try reconnectWithAPicture {
            let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
            XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
            XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        }
    }

    /// The same after a broken session's Reconnect, which stops the old connection at once, a second before the new
    /// client exists (the user's "full reconnect"): the old client waits for the new one to take the picture.
    @MainActor
    func testAPictureComesBackAfterAManualReconnect() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ABORT_AFTER"] = "10"
        try reconnectWithAPicture {
            let failed = app.descendants(matching: .any)["terminal.status.failed"].firstMatch
            XCTAssertTrue(failed.waitForExistence(timeout: 30), "the session never broke")
            let reconnect = app.buttons["Reconnect"]
            XCTAssertTrue(reconnect.waitForExistence(timeout: 5), "no Reconnect")
            reconnect.tap()
            XCTAssertTrue(failed.waitForNonExistence(timeout: 30), "the session never reconnected")
        }
    }

    /// Claude Code draws a frame while `kitty-img` uploads to the same pane, and the frame lands inside the upload:
    /// its title and link end in `ESC \`, which read as the upload's end, and the rest of the upload showed as base64
    /// text. The frame is taken out and drawn after the upload, so the picture shows and no base64 does.
    @MainActor
    func testAPictureWithAnotherProgramsFrameInsideItShowsWithNoBase64() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE_INTERLEAVED"] = "1"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        // The picture is printed two seconds into the connection; the check for a missing one waits 0.3 s.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        attach(app.screenshot(), named: "picture-with-frame")
        // Had the title's `ESC \` ended the upload, the picture would be missing and the rest of it on screen.
        XCTAssertEqual(missingPictureLogLines(), [], "the picture is missing")
        XCTAssertEqual(logLines(of: "passthrough.foreignCut").count, 1, "the frame wasn't taken out")
        XCTAssertTrue(
            logLines(of: "passthrough.foreignCut").first?.contains(" pane=0 sequences=7 ") == true,
            "\(logLines(of: "passthrough.foreignCut"))"
        )
    }

    /// A relaunch: tmux keeps no upload and the app's memory is gone with it, so picture 23 comes back from the
    /// phone's own copy, kept when it first arrived, and is never missing.
    @MainActor
    func testAPictureComesBackAfterARelaunch() throws {
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_ID"] = "6F0E2B5C-3A1D-4E8B-9C7F-2D4A6B8E0F13"
        app.launchEnvironment["VOICEMUX_UI_TEST_KITTY_CACHE"] = "reset"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertEqual(missingPictureLogLines(), [], "the picture was missing before the relaunch")

        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_KITTY_CACHE"] = nil
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = nil
        // The same placeholders come back with the pane, with no upload: tmux kept none.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"] = "23"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let restored = NSPredicate { [unowned self] _, _ in !logLines(of: "kittyImages.restoredFromDisk").isEmpty }
        let result = XCTWaiter.wait(for: [expectation(for: restored, evaluatedWith: nil)], timeout: 15)
        XCTAssertEqual(result, .completed, "not restored: \(logLines(of: "kittyImages.restoreSkipped"))")
        XCTAssertTrue(
            logLines(of: "kittyImages.restoredFromDisk").first?.contains(" kittyImages.restoredFromDisk images=1 ") == true,
            "\(logLines(of: "kittyImages.restoredFromDisk"))"
        )
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attach(app.screenshot(), named: "picture-after-relaunch")
        XCTAssertEqual(missingPictureLogLines(), [], "the picture was missing after the relaunch")
    }

    /// The phone's second relaunch: the pane hydrated at the window's old size, and the window took the client's as
    /// the picture's copy went in. Ghostty dropped the copy while it waited to recapture the pane, and the recapture
    /// brought back only the placeholders. The copy is put back again, and the picture shows.
    @MainActor
    func testAPictureLostToAResizeAsItIsPutBackComesBack() throws {
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_ID"] = "6F0E2B5C-3A1D-4E8B-9C7F-2D4A6B8E0F13"
        app.launchEnvironment["VOICEMUX_UI_TEST_KITTY_CACHE"] = "reset"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertEqual(missingPictureLogLines(), [], "the picture was missing before the relaunch")

        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_KITTY_CACHE"] = nil
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = nil
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"] = "23"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE_RACE"] = "1"
        // Lines above the prompt, so the server's recapture of the pane brings its rows back, placeholders and all.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "20"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let restoredTwice = NSPredicate { [unowned self] _, _ in logLines(of: "kittyImages.restoredFromDisk").count >= 2 }
        let result = XCTWaiter.wait(for: [expectation(for: restoredTwice, evaluatedWith: nil)], timeout: 15)
        // Every event the app logged, for whoever reads a failure: the sizes, the copies put back and those lost.
        let events = XCTAttachment(string: (app.descendants(matching: .any)["terminal.log.events"].firstMatch.value as? String) ?? "")
        events.name = "log-events"
        events.lifetime = .keepAlways
        add(events)
        let restores = { [unowned self] in
            logLines(of: "kittyImages.restoredFromDisk") + logLines(of: "kittyImage.restoreLost")
                + logLines(of: "kittyImages.restoreSkipped")
        }
        XCTAssertEqual(result, .completed, "not put back again: \(restores())")
        XCTAssertFalse(logLines(of: "kittyImage.restoreLost").isEmpty, "the copy wasn't lost: \(restores())")
        // Long enough for the check after the last copy went in.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attach(app.screenshot(), named: "picture-after-the-race")
        let lost = logLines(of: "kittyImage.restoreLost").count
        let restored = logLines(of: "kittyImages.restoredFromDisk").count
        XCTAssertEqual(restored, lost + 1, "the last copy put back was lost too: \(restores())")
        XCTAssertEqual(missingPictureLogLines(), [], "the picture was missing after the relaunch")
    }

    /// Picture 23 arrives in pane 0, `reconnect` loses the connection and gets it back, and then the new client
    /// says it took one upload, and no picture is ever missing.
    @MainActor
    private func reconnectWithAPicture(_ reconnect: () -> Void) throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        // The picture is printed two seconds into the first connection; the check for a missing one waits 0.3 s.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        attach(app.screenshot(), named: "picture-before")
        XCTAssertEqual(missingPictureLogLines(), [], "the picture was missing before any reconnect")
        reconnect()
        let carried = NSPredicate { [unowned self] _, _ in !logLines(of: "kittyImages.carried").isEmpty }
        let result = XCTWaiter.wait(for: [expectation(for: carried, evaluatedWith: nil)], timeout: 15)
        XCTAssertEqual(result, .completed, "no carry: \(logLines(of: "kittyImages.carrySkipped"))")
        XCTAssertTrue(
            logLines(of: "kittyImages.carried").first?.contains(" kittyImages.carried images=1 ") == true,
            "\(logLines(of: "kittyImages.carried"))"
        )
        // Long enough for the new screen's check for missing pictures, after its panes hydrate.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        attach(app.screenshot(), named: "picture-after")
        XCTAssertEqual(missingPictureLogLines(), [], "the picture was missing after the reconnect")
        XCTAssertEqual(logLines(of: "kittyImages.carrySkipped"), [])
    }

    /// The `event` lines of `terminal.log.events`, oldest first.
    private func logLines(of event: String) -> [String] {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        guard probe.exists, let value = probe.value as? String else { return [] }
        return value.split(separator: "\n").map(String.init).filter { $0.contains(" \(event) ") }
    }

    /// The old mark's identifier, which nothing may carry now.
    private func missingPictureMarks() -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "terminal.missingImage")
    }

    /// The `kittyImage.notReceived` lines of `terminal.log.events`, oldest first.
    private func missingPictureLogLines() -> [String] {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        guard probe.exists, let value = probe.value as? String else { return [] }
        return value.split(separator: "\n").map(String.init).filter { $0.contains(" kittyImage.notReceived ") }
    }

    /// Waits until at least `count` lost pictures are logged, each with only its reason, the picture's id and the
    /// pane's id.
    private func waitForMissingPictureLogs(atLeast count: Int, timeout: TimeInterval = 10) -> Bool {
        let logged = NSPredicate { [unowned self] _, _ in missingPictureLogLines().count >= count }
        guard XCTWaiter.wait(for: [expectation(for: logged, evaluatedWith: nil)], timeout: timeout) == .completed
        else { return false }
        for line in missingPictureLogLines() {
            XCTAssertTrue(
                line.hasSuffix(" kittyImage.notReceived reason=placeholders_without_image image=23 pane=0"),
                "the log line: \(line)"
            )
        }
        return true
    }

    /// The preview drawer's header buttons are the same 36 pt circles in every drawer, a file's and an address's, in a
    /// dark theme and a light one. Screenshots of each, for the drawer's raised surface and wrapped lines.
    @MainActor
    func testThePreviewDrawersHeaderButtonsMatch() throws {
        // Every drawer is shown and photographed before any size is checked.
        var offSize: [String] = []
        for theme in ["dracula", "latte"] {
            app.terminate()
            // The server's tmux config names the theme, as a user's does.
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"\#(theme)"}"#
            let terminal = try launchWithAWrappedPath(wrapsItself: true)
            terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()
            XCTAssertTrue(elementWithIdentifier("terminal.preview.title").waitForExistence(timeout: 5))
            XCTAssertTrue(elementWithIdentifier("terminal.preview.content").waitForExistence(timeout: 5))
            // The page draws a moment after its view is there.
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            attach(app.screenshot(), named: "drawer-file-\(theme)")
            offSize += drawerButtonsOffSize(["terminal.preview.share", "terminal.preview.refresh"], in: "file, \(theme)")
        }

        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"dracula"}"#
        let address = "https://example.com/voicemux/docs/guides/previews/opening-a-printed-address?tab=drawer&step=2"
        let terminal = try launchWithAWrappedPath(wrapsItself: true, text: address)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()
        XCTAssertTrue(elementWithIdentifier("terminal.preview.urlBar").waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach(app.screenshot(), named: "drawer-address-dracula")
        offSize += drawerButtonsOffSize(
            ["terminal.preview.openInSafari", "terminal.preview.share", "terminal.preview.refresh"], in: "address"
        )

        // A server's localhost address: laid out as a web address is, with the page's title over the address's host
        // and port, the whole address in the bar and a reload beside it; no share or Safari, which the phone can't
        // reach the server's localhost with.
        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"dracula"}"#
        let local = "http://localhost:8765/index.html?tab=drawer&step=2"
        let localTerminal = try launchWithAWrappedPath(wrapsItself: true, text: local)
        localTerminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()
        let bar = elementWithIdentifier("terminal.preview.urlBar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "no address bar in the localhost drawer")
        XCTAssertEqual(bar.label, local)
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let titled = expectation(for: NSPredicate(format: "label CONTAINS %@", "Local test page"), evaluatedWith: title)
        XCTAssertEqual(XCTWaiter().wait(for: [titled], timeout: 10), .completed, "the page's title: \(title.label)")
        XCTAssertTrue(title.label.contains("localhost:8765"), "the host and port under it: \(title.label)")
        XCTAssertFalse(elementWithIdentifier("terminal.preview.share").exists, "share in the localhost drawer")
        XCTAssertFalse(elementWithIdentifier("terminal.preview.openInSafari").exists, "Safari in the localhost drawer")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach(app.screenshot(), named: "drawer-localhost-dracula")
        offSize += drawerButtonsOffSize(["terminal.preview.refresh"], in: "localhost")
        XCTAssertEqual(offSize, [], "every header button a 36 pt circle")
        XCTAssertEqual(drawerButtonSizes.count, 1, "every drawer's buttons the same size, in tenths of a point: \(drawerButtonSizes)")
    }

    /// Each of the drawer's buttons that isn't a 36 pt circle, named. The sheet at half height reports its content a
    /// little under full scale (36 pt reads as 34.6, the old 40 pt as 38.4), so a button passes square and no wider
    /// than 36 pt; `drawerButtonSizes` gathers every size, to check they all match.
    @MainActor
    private func drawerButtonsOffSize(_ identifiers: [String], in drawer: String) -> [String] {
        identifiers.compactMap { identifier in
            let button = elementWithIdentifier(identifier)
            guard button.waitForExistence(timeout: 5) else { return "\(identifier) missing in the \(drawer) drawer" }
            let size = button.frame.size
            drawerButtonSizes.insert(Int((size.width * 10).rounded()))
            guard abs(size.width - size.height) > 0.5 || size.width > 36.5 || size.width < 30 else { return nil }
            return "\(identifier) is \(size.width)x\(size.height) in the \(drawer) drawer"
        }
    }

    private var drawerButtonSizes: Set<Int> = []

    /// A hold on a path a shell operator follows (Claude Code's `Bash(cd ~/Development/scratch &&`, the row ending
    /// at the `&&`) selects the path alone, and Copy and Preview take only it: Ghostty's link pattern runs on over
    /// the space into the `&&`.
    @MainActor
    func testAHoldOnAPathBeforeAShellOperatorSelectsThePathAlone() throws {
        _ = try launchWithAWrappedPath(wrapsItself: false, text: "cd ~/Development/scratch &&")
        // Each copy starts a row; the path takes columns 3 to 23.
        let path = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 8 * 10.5, dy: 138.3 + 17.5 * 2))
        UIPasteboard.general.string = "VOICEMUX_OPERATOR_COPY_SENTINEL"
        path.press(forDuration: 1.0)
        let copy = waitForCopyMenuItem(timeout: 5)
        attach(app.screenshot(), named: "hold-on-a-path-before-an-operator")
        // The selection ends on the path's last cell, column 23 (8 points a column), not on the `&&` at 25 and 26.
        let end = app.otherElements["terminal.selection.end"].firstMatch
        XCTAssertTrue(end.waitForExistence(timeout: 3), "no selection end handle")
        XCTAssertLessThan(end.frame.midX, 8 * 24.5, "the selection runs past the path: \(end.frame)")
        XCTAssertGreaterThan(end.frame.midX, 8 * 22.5, "the selection stops short of the path: \(end.frame)")
        copy.tap()
        XCTAssertEqual(pasteIntoEmptyComposer(), "~/Development/scratch", "the selection took the operator")
        clearAndCloseComposer()

        path.press(forDuration: 1.0)
        let preview = app.menuItems["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "no menu for the second hold")
        preview.tap()
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "no preview opened")
        XCTAssertTrue(title.label.contains("scratch, ~/Development"), title.label)
        XCTAssertFalse(title.label.contains("&"), "the preview took the operator: \(title.label)")
    }

    /// A hold on a path selects all of it, over every row it wraps onto, with only Preview and Copy to choose.
    @MainActor
    func testAHoldOnAWrappedPathSelectsItWholeWithPreviewAndCopy() throws {
        let terminal = try launchWithAWrappedPath(wrapsItself: true)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).press(forDuration: 1.0)
        let preview = app.menuItems["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["Copy"].exists)
        XCTAssertEqual(app.menuItems.count, 2, "only Preview and Copy")
        attach(app.screenshot(), named: "hold-on-a-wrapped-path")
        preview.tap()
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.contains(Self.wrappedPathName), title.label)
        XCTAssertTrue(title.label.contains(Self.wrappedPathFolder), title.label)
    }

    /// A tap on a web address the program wrapped opens it in the drawer, under an address bar showing all of it.
    @MainActor
    func testATapOnAWrappedAddressOpensItInTheDrawer() throws {
        let address = "https://example.com/voicemux/docs/guides/previews/opening-a-printed-address?tab=drawer&step=2"
        let terminal = try launchWithAWrappedPath(wrapsItself: true, text: address)
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.30)).tap()
        let bar = elementWithIdentifier("terminal.preview.urlBar")
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "no web view opened")
        XCTAssertEqual(bar.label, address)
        XCTAssertTrue(elementWithIdentifier("terminal.preview.openInSafari").exists)
        XCTAssertTrue(elementWithIdentifier("terminal.preview.share").exists)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach(app.screenshot(), named: "address-in-the-drawer")
    }

    /// The shell command of cut 15, cut into rows at the pane's edge as a recapture prints it back: a tap on any row
    /// of its path opens all of it, and when the path holds a shell variable, no part of it opens at all.
    @MainActor
    func testATapOnACommandsPathCutAtTheEdgeOpensAllOrNothing() throws {
        let command = "bash-5.3$ clear; for f in 1-trust-boundaries 2-ssh-connect 3-voice-agent; do echo $f; "
            + "kitty-img -w 36 -H 12 /Users/kylemcfarland/Development/scratch/voicemux-security/$f-600.png; done"
        // At the simulator's 50 columns the path runs from row 2, column 8, to row 3, column 26.
        let cells = [(row: 2, column: 20), (row: 3, column: 5), (row: 3, column: 22)]

        var terminal = try launchWithAWrappedPath(wrapsItself: true, text: command, bare: true)
        attach(app.screenshot(), named: "command-with-a-variable")
        for cell in cells {
            tapCell(cell, in: terminal)
            XCTAssertFalse(
                elementWithIdentifier("terminal.preview.title").waitForExistence(timeout: 2),
                "a tap on \(cell) of a path with a variable opened it"
            )
        }

        app.terminate()
        terminal = try launchWithAWrappedPath(
            wrapsItself: true, text: command.replacingOccurrences(of: "$f-600.png", with: "a-600.png "), bare: true
        )
        attach(app.screenshot(), named: "command-naming-one-file")
        for cell in cells.prefix(2) {
            tapCell(cell, in: terminal)
            let title = elementWithIdentifier("terminal.preview.title")
            XCTAssertTrue(title.waitForExistence(timeout: 5), "no preview opened for a tap on \(cell)")
            XCTAssertTrue(title.label.contains("a-600.png"), "a tap on \(cell) opened \(title.label)")
            XCTAssertTrue(
                title.label.contains("/Users/kylemcfarland/Development/scratch/voicemux-security"),
                "a tap on \(cell) opened \(title.label)"
            )
            XCTAssertTrue(waitForElementToDisappear(swipePreviewSheetDown(), timeout: 5))
        }
    }

    /// Taps the middle of a cell of the pane's grid, on the simulator's iPhone at the default font: its first row's
    /// middle 138 points down the screen, rows 17.5 points apart, columns 8.
    private func tapCell(_ cell: (row: Int, column: Int), in terminal: XCUIElement) {
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 8 * (CGFloat(cell.column) + 0.5), dy: 138.3 + 17.5 * CGFloat(cell.row)))
            .tap()
    }

    private static let wrappedPathFolder = "/home/demo/projects/voicemux/VoiceMuxApp/Sources/Preview/Components/Sheets/Drawer"
    private static let wrappedPathName = "TerminalPreviewWrappedPathFixture.swift"

    /// Opens a pane full of copies of a 121-character path, each wrapped across three rows at the phone's width: by
    /// the terminal, by the program with an indent as Ink does, or (`bare`) cut at the edge as a recapture prints it.
    @MainActor
    private func launchWithAWrappedPath(wrapsItself: Bool, text: String? = nil, bare: Bool = false) throws -> XCUIElement {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH"] = text ?? Self.wrappedPathFolder + "/" + Self.wrappedPathName
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"] = wrapsItself ? (bare ? "bare" : "1") : "0"
        app.launchEnvironment["VOICEMUX_UI_TEST_PREVIEW_STUBS"] = "1"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        // The pane prints the copies a moment after it attaches.
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        return terminal
    }

    /// A tap on a path while an attachment drawer is at half height does nothing: before, it opened no preview then,
    /// but one popped up on its own when the drawer closed. With the drawer closed, the same tap previews the path.
    @MainActor
    func testATapOnAPathWhileADrawerIsUpOpensNoPreviewLater() throws {
        let terminal = try launchWithAWrappedPath(wrapsItself: false)
        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        pasteSolidPicture(.red, into: field)
        let chip = app.buttons["Preview Pasted image"]
        XCTAssertTrue(waitUntil(chip, isEnabled: true, timeout: 10))
        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let pager = app.descendants(matching: .any)["terminal.attachments.preview.pager"].firstMatch
        XCTAssertTrue(pager.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(pager.frame.minY, terminal.frame.height * 0.3, "The drawer is at half height.")

        let path = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.22))
        path.tap()
        attach(app.screenshot(), named: "path-tapped-under-drawer")
        let title = elementWithIdentifier("terminal.preview.title")
        XCTAssertFalse(title.waitForExistence(timeout: 2), "A preview opened over the drawer.")

        app.buttons["terminal.attachments.preview.close"].firstMatch.tap()
        XCTAssertTrue(pager.waitForNonExistence(timeout: 5))
        XCTAssertFalse(title.waitForExistence(timeout: 3), "The tap's preview opened once the drawer closed.")

        path.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "With no drawer up, the path previews.")
    }

    /// The same for a tap on a picture: with an attachment drawer up it opens nothing, then or once the drawer
    /// closes. The simulated pane draws a small pink picture under its first line, just above the cursor, so the keyboard
    /// doesn't slide it away.
    @MainActor
    func testATapOnAPictureWhileADrawerIsUpOpensNoPreviewLater() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let picture = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 50, dy: 176))

        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        pasteSolidPicture(.red, into: field)
        let chip = app.buttons["Preview Pasted image"]
        XCTAssertTrue(waitUntil(chip, isEnabled: true, timeout: 10))
        chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let pager = app.descendants(matching: .any)["terminal.attachments.preview.pager"].firstMatch
        XCTAssertTrue(pager.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(pager.frame.minY, 300, "The drawer is at half height, below the picture.")

        picture.tap()
        attach(app.screenshot(), named: "picture-tapped-under-drawer")
        let preview = app.descendants(matching: .any)["terminal.imagePreview"].firstMatch
        XCTAssertFalse(preview.waitForExistence(timeout: 2), "A picture preview opened over the drawer.")

        app.buttons["terminal.attachments.preview.close"].firstMatch.tap()
        XCTAssertTrue(pager.waitForNonExistence(timeout: 5))
        XCTAssertFalse(preview.waitForExistence(timeout: 3), "The tap's preview opened once the drawer closed.")

        picture.tap()
        attach(app.screenshot(), named: "picture-tapped")
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "With no drawer up, the picture previews.")
    }

    /// With the keyboard up the image drawer is squeezed above it. A tall picture spans the drawer's width, its top
    /// first, to scroll for the rest, with no zoom hint; the header keeps its two lines and its buttons. The
    /// simulated pane draws an 8 by 40 picture just above the cursor, so the keyboard doesn't slide it away.
    @MainActor
    func testATallPictureFillsTheWidthOfADrawerTheKeyboardSquishes() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE"] = "23"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PICTURE_TALL"] = "1"
        launchSeededSimulatorTerminal()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        if !waitForSoftwareKeyboardOnScreen(timeout: 2) {
            app.buttons["terminal.keyboard"].tap()
        }
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 8), "The keyboard is up.")

        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 50, dy: 176)).tap()
        let preview = app.descendants(matching: .any)["terminal.imagePreview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "The picture previews.")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        attach(app.screenshot(), named: "tall-picture-squished")
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 2), "The keyboard stayed up.")

        let picture = app.images["terminal.imagePreview.picture"].firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 3))
        let keyboardTop = app.keyboards.firstMatch.frame.minY
        XCTAssertGreaterThanOrEqual(
            picture.frame.width, preview.frame.width * 0.9,
            "The picture spans the drawer: \(picture.frame) in \(preview.frame)"
        )
        XCTAssertLessThan(picture.frame.minY + 40, keyboardTop, "The picture's top is above the keyboard.")
        XCTAssertGreaterThan(picture.frame.maxY, keyboardTop, "The rest of the picture is below, to scroll to.")
        XCTAssertFalse(app.staticTexts["Pinch or double tap to zoom"].exists, "The hint gives its room to the picture.")

        let title = app.descendants(matching: .any)["terminal.imagePreview.title"].firstMatch
        XCTAssertTrue(title.label.contains("8 \u{00D7} 40 \u{00B7} ui-test"), "The header keeps its second line: \(title.label)")
        XCTAssertGreaterThan(app.buttons["terminal.imagePreview.expand"].frame.height, 32, "The buttons keep their size.")
    }

    @MainActor
    private func assertATapOnAWrappedPathPreviewsTheWholePath(wrapsItself: Bool) throws {
        let folder = Self.wrappedPathFolder
        let name = Self.wrappedPathName
        let terminal = try launchWithAWrappedPath(wrapsItself: wrapsItself)
        attach(app.screenshot(), named: "wrapped-path-\(wrapsItself ? "by-program" : "by-terminal")")

        // The screen is full of copies three rows each, so taps a few rows apart land on different parts.
        for dy in [0.22, 0.30, 0.38] {
            terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: dy)).tap()
            let title = elementWithIdentifier("terminal.preview.title")
            XCTAssertTrue(title.waitForExistence(timeout: 5), "no preview opened for a tap at \(dy)")
            XCTAssertTrue(title.label.contains(name), "a tap at \(dy) opened \(title.label)")
            XCTAssertTrue(title.label.contains(folder), "a tap at \(dy) opened \(title.label)")
            attach(app.screenshot(), named: "preview-\(dy)")
            XCTAssertTrue(waitForElementToDisappear(swipePreviewSheetDown(), timeout: 5))
        }
    }

    func testLiveTerminalRelativeFilePreviewWhenConfigured() throws {
        try requireLivePreparedFixture("relative-file-preview")
        let sessionName = try generatedLiveLatencySessionName("relative-preview")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        XCTAssertFalse(app.keyboards.firstMatch.exists)
        guard waitForStableLiveTerminalScreenshot(
            minDistinctColors: 1,
            minNonBackgroundPixels: 350,
            attachmentName: "live-terminal-relative-preview-ready"
        ) != nil else {
            return
        }

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let relativeFileCoordinate = terminal.coordinate(
            withNormalizedOffset: CGVector(dx: 0.12, dy: 0.02)
        )
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.60)).tap()
        let softwareKeyboard = app.keyboards.firstMatch
        XCTAssertTrue(
            softwareKeyboard.waitForExistence(timeout: 5),
            "The Preview regression run must begin from a visible software keyboard."
        )
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 10),
            "The Preview regression run must use an on-screen keyboard, not only an off-screen accessibility keyboard element."
        )
        relativeFileCoordinate.press(forDuration: 0.70)

        let preview = waitForSelectionMenuItem("Preview", timeout: 5)
        let copy = waitForCopyMenuItem(timeout: 5)
        let itemsShareRow = abs(preview.frame.midY - copy.frame.midY)
            <= min(preview.frame.height, copy.frame.height) * 0.25
        if itemsShareRow {
            XCTAssertLessThan(
                preview.frame.minX,
                copy.frame.minX,
                "Preview should precede Copy in the terminal selection menu."
            )
        } else {
            XCTAssertLessThan(
                preview.frame.minY,
                copy.frame.minY,
                "Preview should precede Copy in the terminal selection menu."
            )
        }

        print("VOICEMUX_PREVIEW_E2E_BEGIN")
        fflush(stdout)
        defer {
            print("VOICEMUX_PREVIEW_E2E_END")
            fflush(stdout)
        }
        let previewOpenStarted = ProcessInfo.processInfo.systemUptime
        preview.tap()

        let previewContent = elementWithIdentifier("terminal.preview.content")
        let previewFailure = elementWithIdentifier("terminal.preview.failure")

        let previewDeadline = Date().addingTimeInterval(20)
        while Date() < previewDeadline,
              !previewContent.exists,
              !previewFailure.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertFalse(
            previewFailure.exists,
            "The relative text fixture should not enter the preview failure state."
        )
        XCTAssertTrue(
            previewContent.exists,
            "The relative text fixture should become previewable."
        )
        XCTAssertGreaterThan(previewContent.frame.width, 100)
        XCTAssertGreaterThan(previewContent.frame.height, 100)
        guard waitForRenderedPreviewContent(
            previewContent,
            attachmentName: "live-terminal-relative-file-preview"
        ) != nil else {
            return
        }
        print(String(
            format: "VOICEMUX_PREVIEW_OPEN_MS %.1f",
            (ProcessInfo.processInfo.systemUptime - previewOpenStarted) * 1_000
        ))
        fflush(stdout)

        let previewCloseStarted = ProcessInfo.processInfo.systemUptime
        let previewTitle = swipePreviewSheetDown()
        XCTAssertTrue(
            waitForElementToDisappear(previewTitle, timeout: 5),
            "A swipe down should return directly to the retained terminal."
        )
        print(String(
            format: "VOICEMUX_PREVIEW_CLOSE_MS %.1f",
            (ProcessInfo.processInfo.systemUptime - previewCloseStarted) * 1_000
        ))
        fflush(stdout)
        waitForLiveTerminalInputReady(timeout: 10)
        XCTAssertTrue(terminal.exists)
        XCTAssertTrue(
            softwareKeyboard.waitForExistence(timeout: 5),
            "Returning from Preview should restore the visible software keyboard."
        )
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 10),
            "Returning from Preview should restore the on-screen keyboard geometry."
        )
        attach(name: "live-terminal-absolute-preview-returned")

        relativeFileCoordinate.press(forDuration: 0.70)
        let copyAfterReturn = waitForCopyMenuItem(timeout: 5)
        XCTAssertTrue(
            waitForSelectionMenuItem("Preview", timeout: 5).exists,
            "Returning from Preview must preserve terminal long-press selection."
        )
        copyAfterReturn.tap()

        relativeFileCoordinate.press(forDuration: 0.70)
        let rapidPreview = waitForSelectionMenuItem("Preview", timeout: 5)
        print("VOICEMUX_PREVIEW_RAPID_DISMISS_BEGIN")
        fflush(stdout)
        rapidPreview.tap()
        XCTAssertTrue(
            elementWithIdentifier("terminal.preview.title").waitForExistence(timeout: 2),
            "Preview chrome should appear immediately while the file is loading."
        )
        let rapidTitle = swipePreviewSheetDown()
        XCTAssertTrue(
            waitForElementToDisappear(rapidTitle, timeout: 5),
            "An immediate swipe down should return to the retained terminal."
        )
        waitForLiveTerminalInputReady(timeout: 10)
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 10),
            "Immediate Preview dismissal must leave the keyboard and terminal geometry usable."
        )
        print("VOICEMUX_PREVIEW_RAPID_DISMISS_END")
        fflush(stdout)

        relativeFileCoordinate.press(forDuration: 0.70)
        let copyAfterRapidDismiss = waitForCopyMenuItem(timeout: 5)
        XCTAssertTrue(
            copyAfterRapidDismiss.exists,
            "Immediate Preview dismissal must not wedge terminal interaction."
        )
        copyAfterRapidDismiss.tap()

        let pathScenarios = [
            (token: "./README.md", name: "dot-relative", shouldPreview: true),
            (token: "index.html", name: "static-html-relative-assets", shouldPreview: true),
            (token: "http://127.0.0.1:18923/", name: "live-localhost", shouldPreview: true),
            (token: "/etc/hosts", name: "absolute-extensionless", shouldPreview: true),
            (token: "does-not-exist.md", name: "missing", shouldPreview: false),
        ]
        for scenario in pathScenarios {
            sendTerminalCommand(scenario.token)
            guard waitForStableLiveTerminalScreenshot(
                minDistinctColors: 1,
                minNonBackgroundPixels: 350,
                attachmentName: "live-terminal-preview-candidate-\(scenario.name)"
            ) != nil else {
                return
            }

            relativeFileCoordinate.press(forDuration: 0.70)
            let scenarioPreview = waitForSelectionMenuItem("Preview", timeout: 5)
            scenarioPreview.tap()

            let scenarioContent = elementWithIdentifier("terminal.preview.content")
            let scenarioFailure = elementWithIdentifier("terminal.preview.failure")
            let scenarioDeadline = Date().addingTimeInterval(20)
            while Date() < scenarioDeadline,
                  !scenarioContent.exists,
                  !scenarioFailure.exists {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }

            if scenario.shouldPreview {
                XCTAssertTrue(
                    scenarioContent.exists,
                    "\(scenario.token) should render through Preview."
                )
                XCTAssertFalse(scenarioFailure.exists)
                guard waitForRenderedPreviewContent(
                    scenarioContent,
                    attachmentName: "live-terminal-preview-content-\(scenario.name)"
                ) != nil else {
                    return
                }
                if scenario.name == "static-html-relative-assets"
                    || scenario.name == "live-localhost" {
                    let firstLoad = app.staticTexts["Reload count 1"].firstMatch
                    XCTAssertTrue(
                        firstLoad.waitForExistence(timeout: 10),
                        "\(scenario.token) should execute its first page load."
                    )
                    let refresh = app.buttons["terminal.preview.refresh"].firstMatch
                    XCTAssertTrue(refresh.waitForExistence(timeout: 5))
                    refresh.tap()
                    XCTAssertTrue(
                        app.staticTexts["Reload count 2"].firstMatch
                            .waitForExistence(timeout: 10),
                        "Refresh should reload \(scenario.token) in the existing web view."
                    )
                }
            } else {
                XCTAssertTrue(
                    scenarioFailure.exists,
                    "A missing relative file should expose Preview's failure state."
                )
                XCTAssertFalse(scenarioContent.exists)
            }

            XCTAssertTrue(waitForElementToDisappear(swipePreviewSheetDown(), timeout: 5))
            waitForLiveTerminalInputReady(timeout: 10)
            XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 10))
        }

        sendTerminalCommand("ordinaryword")
        guard waitForStableLiveTerminalScreenshot(
            minDistinctColors: 1,
            minNonBackgroundPixels: 350,
            attachmentName: "live-terminal-non-preview-word"
        ) != nil else {
            return
        }
        relativeFileCoordinate.press(forDuration: 0.70)
        let ordinaryCopy = waitForCopyMenuItem(timeout: 5)
        let anyPreviewAction = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Preview"))
            .firstMatch
        XCTAssertFalse(
            anyPreviewAction.waitForExistence(timeout: 0.5),
            "An ordinary word must remain Copy-only."
        )
        ordinaryCopy.tap()

        openWindowsSheet()
        tapPickerButton(identifier: "terminal.window.new", fallbackLabel: "New Window")
        waitForLiveTerminalReady(timeout: 30)

        openWindowsSheet()
        XCTAssertTrue(app.buttons["terminal.window.tile.1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["terminal.window.tile.2"].waitForExistence(timeout: 10))
        tapPickerButton(identifier: "terminal.window.tile.1", fallbackLabel: "Window 1 of 2")
        waitForLiveTerminalReady(timeout: 30)

        terminal.swipeLeft(velocity: .slow)
        waitForLiveTerminalReady(timeout: 30)
        terminal.swipeRight(velocity: .slow)
        waitForLiveTerminalReady(timeout: 30)

        if !softwareKeyboard.exists {
            terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.60)).tap()
        }
        XCTAssertTrue(
            waitForSoftwareKeyboardOnScreen(timeout: 10),
            "Window navigation after Preview should leave terminal input available."
        )
        relativeFileCoordinate.press(forDuration: 0.70)
        let copyAfterWindowNavigation = waitForCopyMenuItem(timeout: 5)
        XCTAssertTrue(
            copyAfterWindowNavigation.exists,
            "Window navigation after Preview must not disable terminal long-press selection."
        )
        copyAfterWindowNavigation.tap()

        hideKeyboardIfPresent()
        relativeFileCoordinate.press(forDuration: 0.70)
        XCTAssertTrue(
            waitForCopyMenuItem(timeout: 5).exists,
            "Window navigation after Preview must preserve selection after hiding the keyboard."
        )

        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "ordinaryword"
        )
    }

    /// A hold then a sideways drag sends one arrow per step of travel, and nothing more while the thumb rests.
    func testLiveTerminalLongPressSteeringWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("steering")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        sendTerminalCommand(arrowKeyCollector(name: "STEER", passes: "l == 4 && r + u + d == 0"))
        hideKeyboardIfPresent()

        // Four and a half steps: half a step clear of the fourth arrow and the fifth, as a synthesized drag can end a
        // point or so off.
        let travel = 4.5 * Self.columnTravel / terminal.frame.width
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: 0.50))
            .press(
                forDuration: 0.55,
                thenDragTo: terminal.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.60 - travel, dy: 0.50)
                ),
                withVelocity: .slow,
                thenHoldForDuration: 0.90
            )

        RunLoop.current.run(until: Date().addingTimeInterval(4.5))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_STEER_OK"
        )
    }

    /// Nothing repeats: eight steps down send four arrows, resting there sends nothing more, and easing back less
    /// than a step sends none up.
    @MainActor
    func testLiveTerminalFollowSendsFourAndNeverRepeatsWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("follow-turn")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        sendTerminalCommand(arrowKeyCollector(name: "TURN", passes: "d == 4 && u + l + r == 0"))
        hideKeyboardIfPresent()

        let frame = terminal.frame
        let start = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        try TouchPath.play(from: start, [
            .hold(0.6),
            .move(to: CGPoint(x: start.x, y: start.y + 8 * Self.rowTravel), over: 0.4),
            .hold(1.2),
            .move(to: CGPoint(x: start.x, y: start.y + 7.5 * Self.rowTravel), over: 0.1),
            .hold(1.0),
        ])

        RunLoop.current.run(until: Date().addingTimeInterval(4))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_TURN_OK"
        )
    }

    /// Within a second of letting go, a touch carries the drag on without the hold; a tap in that second ends it, so
    /// a drag after the tap sends nothing.
    @MainActor
    func testLiveTerminalFollowRegripCarriesOnUntilATapWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("follow-regrip")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        sendTerminalCommand(arrowKeyCollector(name: "REGRIP", passes: "d == 5 && u + l + r == 0"))
        hideKeyboardIfPresent()

        let frame = terminal.frame
        let first = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.35)
        let second = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        // 3.25 steps with the hold, then 2.25 steps re-gripped without it.
        try TouchPath.play(from: first, [
            .hold(0.6), .move(to: CGPoint(x: first.x, y: first.y + 3.25 * Self.rowTravel), over: 0.3),
        ])
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        try TouchPath.play(from: second, [
            .move(to: CGPoint(x: second.x, y: second.y + 2.25 * Self.rowTravel), over: 0.3),
        ])
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        try TouchPath.play(from: second, [.hold(0.05)])
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        try TouchPath.play(from: second, [.move(to: CGPoint(x: second.x + 40, y: second.y), over: 0.3)])

        RunLoop.current.run(until: Date().addingTimeInterval(4))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_REGRIP_OK"
        )
    }

    /// A tap on the scroll to bottom button while a fling is still coasting takes the pane to its bottom: one tap,
    /// not one to stop the fling and another to go down.
    @MainActor
    func testScrollToBottomTapDuringAFlingGoesToTheBottom() throws {
        let (terminal, button) = try launchScrolledUpSimulatedPane()
        let target = CGPoint(x: button.frame.midX, y: button.frame.midY)

        let frame = terminal.frame
        let start = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.25)
        try TouchPath.play(from: start, [.move(to: CGPoint(x: start.x, y: start.y + 300), over: 0.1)])
        try TouchPath.play(from: target, [.hold(0.05)])

        XCTAssertTrue(button.waitForNonExistence(timeout: 2), "the pane did not go to the bottom")
        attach(app.screenshot(), named: "after-tap")
    }

    /// A pane scrolled up into its history opens at the same lines after the connection drops and comes back. The
    /// simulated server's panes print their lines once; the reconnect reads them back as history, as tmux's
    /// capture-pane does, so the same lines mean the same rows above the bottom and the same rows in all.
    @MainActor
    func testAReconnectKeepsTheLinesThePaneWasScrolledTo() throws {
        try assertReconnectKeepsTheScrolledLines(printedWhileAway: 0)
    }

    /// Lines the pane printed while the connection was down sit below the ones the user was reading, so the
    /// reconnected pane is that many rows further from its bottom, on the same lines.
    @MainActor
    func testAReconnectKeepsTheScrolledLinesWhenThePanePrintedMeanwhile() throws {
        try assertReconnectKeepsTheScrolledLines(printedWhileAway: 25)
    }

    /// After the reconnect the window goes back to this client's size: tmux pauses the pane, which is recaptured
    /// (its history erased and replayed), and the pane's program redraws its last lines, a few times. The pane
    /// stays on the lines it showed through all of it, instead of dropping to live output.
    @MainActor
    func testAReconnectKeepsTheScrolledLinesThroughTheRedrawsAfterIt() throws {
        try assertReconnectKeepsTheScrolledLines(printedWhileAway: 25, disturbed: true)
    }

    /// The window goes to another client's width while this one is away (a Mac at 158 columns), so the pane
    /// comes back wrapped at 158 and only then returns to this client's width, redrawing as it goes. Its lines
    /// are longer than the window, so they wrap differently at each width; the pane still ends on the lines it
    /// showed.
    @MainActor
    func testAReconnectKeepsTheScrolledLinesThroughAnotherClientsWidth() throws {
        try assertReconnectKeepsTheScrolledLines(
            printedWhileAway: 25, disturbed: true, lines: 300, lineWidth: 120, reconnectWidth: 158
        )
    }

    @MainActor
    private func assertReconnectKeepsTheScrolledLines(
        printedWhileAway: Int,
        disturbed: Bool = false,
        lines: Int = 600,
        lineWidth: Int? = nil,
        reconnectWidth: Int? = nil,
        historyComesLate: Bool = false
    ) throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(lines)"
        // Long enough for the swipes into the history first.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "30"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        if let lineWidth { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"] = "\(lineWidth)" }
        if let reconnectWidth { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH"] = "\(reconnectWidth)" }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"] = "\(printedWhileAway)"
        if disturbed { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] = "1" }
        if historyComesLate { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LATE_HISTORY"] = "1" }
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(4))

        let position = app.otherElements["terminal.scroll.position"].firstMatch
        let before = try swipeIntoHistory(terminal, position: position)
        let beforeTop = before.split(separator: "|", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        let parts = (before.split(separator: "|").first ?? "").split(separator: "/").compactMap { Int($0) }
        XCTAssertEqual(parts.count, 2, before)
        XCTAssertGreaterThan(parts.first ?? 0, 0, "the swipe didn't scroll the pane up: \(before)")
        attach(app.screenshot(), named: "before-\(before)")

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        if historyComesLate {
            // The last screen gives way only once the new terminal is at the same lines, so the first lines the
            // user sees of it are those.
            let kept = app.descendants(matching: .any)["terminal.reconnect.kept"].firstMatch
            XCTAssertTrue(kept.waitForExistence(timeout: 10), "no last screen was kept")
            XCTAssertTrue(kept.waitForNonExistence(timeout: 30), "the last screen was kept for good")
            let shown = position.value as? String
            let shownTop = shown?.split(separator: "|", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
            attach(app.screenshot(), named: "shown-\(shown ?? "?")")
            XCTAssertEqual(shownTop, beforeTop, "the new terminal showed other lines first (before \(before), shown \(shown ?? "?"))")
        }
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let after = position.value as? String
        attach(app.screenshot(), named: "after-\(after ?? "?")")
        // The same lines: the same row at the top of the screen. Each line printed meanwhile adds as many rows
        // below it as the line wraps to in the simulated window, 83 columns.
        let afterTop = after?.split(separator: "|", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        XCTAssertFalse(beforeTop.isEmpty, before)
        // Through a width change the rows can change (the reflow and recaptures), so only the lines count: the
        // top row is of the same line, though which of the line's rows tops the screen is lost at the wider
        // width, where the line takes one row.
        guard reconnectWidth == nil else {
            func line(_ row: String) -> String? { row.firstMatch(of: /line (\d+)/).map { String($0.1) } }
            XCTAssertNotNil(line(beforeTop), before)
            XCTAssertEqual(line(afterTop), line(beforeTop), "the reconnected pane isn't at the lines it showed (before \(before), after \(after ?? "?"))")
            // The other client's width came first, fitted to the screen, and this client's width came back after
            // it, at full size.
            let scales = logLines(of: "pane.scaled")
            XCTAssertTrue(scales.contains { $0.contains(" columns=\(reconnectWidth ?? 0) ") }, "never at the other client's width: \(scales)")
            XCTAssertTrue(scales.last?.contains(" scale=1.000 ") == true, "not back at this client's width: \(scales)")
            return
        }
        XCTAssertEqual(afterTop, beforeTop, "the reconnected pane isn't at the lines it showed (before \(before), after \(after ?? "?"))")
        let rowsPerLine = lineWidth.map { ($0 + 82) / 83 } ?? 1
        let afterRows = (after?.split(separator: "|").first ?? "").split(separator: "/").first.flatMap { Int($0) }
        XCTAssertEqual(afterRows, (parts.first ?? 0) + printedWhileAway * rowsPerLine, "rows above the bottom: \(after ?? "?")")
    }

    /// Another client (a Mac at 158 columns) holds the window while this one is away. The reconnect keeps the last
    /// screen until the window is back at this client's width and drawn there, then fades it out, so the window
    /// is never seen fitted small or redrawing.
    @MainActor
    func testAReconnectAtAnotherClientsWidthKeepsTheLastScreenUntilTheWindowIsBack() throws {
        launchReconnectingAtAnotherClientsWidth()
        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        attachLogEvents()

        XCTAssertEqual(logLines(of: "fit.held").count, 1, "the last screen wasn't held for the window")
        XCTAssertTrue(logLines(of: "fit.held").first?.hasSuffix(" reason=wide") == true, "\(logLines(of: "fit.held"))")
        XCTAssertEqual(logLines(of: "fit.released").count, 1, "the hold didn't end as the window fit")
        XCTAssertEqual(logLines(of: "fit.timeout"), [], "the hold ran out")
        // The window was back at full size, and redrawn there, before the last screen gave way.
        func number(_ line: String?) -> Int? { line?.split(separator: " ").first.flatMap { Int($0) } }
        let fullSize = number(logLines(of: "pane.scaled").last { $0.contains(" scale=1.000 ") })
        let settled = number(logLines(of: "redraw.settled").last)
        let released = number(logLines(of: "fit.released").first)
        XCTAssertNotNil(fullSize, "never back at full size")
        XCTAssertLessThan(fullSize ?? .max, released ?? 0, "the last screen gave way before the window was back")
        XCTAssertLessThan(settled ?? .max, released ?? 0, "the last screen gave way before the window was redrawn")
        XCTAssertFalse(app.descendants(matching: .any)["terminal.reconnect.fitting"].exists, "the veil showed")
    }

    /// The other client keeps the window wide past the hold's limit: the last screen gives way, and a veil says
    /// the window is still being fitted until it is.
    @MainActor
    func testAWindowHeldWideTooLongIsVeiledUntilItFits() throws {
        launchReconnectingAtAnotherClientsWidth(returnAfterMilliseconds: 6000)
        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        let veil = app.descendants(matching: .any)["terminal.reconnect.fitting"]
        XCTAssertTrue(veil.waitForExistence(timeout: 15), "no veil once the hold ran out")
        attach(app.screenshot(), named: "veiled")
        XCTAssertTrue(veil.waitForNonExistence(timeout: 10), "the veil stayed once the window fit")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachLogEvents()
        XCTAssertEqual(logLines(of: "fit.timeout").count, 1)
        XCTAssertTrue(logLines(of: "fit.timeout").first?.hasSuffix(" reason=wide") == true, "\(logLines(of: "fit.timeout"))")
        XCTAssertEqual(logLines(of: "fit.veilEnded").map { $0.hasSuffix(" reason=fitted") }, [true])
    }

    /// A Claude-like pane (a live region drawn in synchronized updates, reprinted on a resize) whose connection
    /// drops after 12 seconds; the reconnect finds the window at 158 columns, another client's.
    @MainActor
    private func launchReconnectingAtAnotherClientsWidth(returnAfterMilliseconds: Int? = nil) {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "200"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"] = "120"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] =
            "ink_live=8,ink_fps=10,ink_stream=1,sync,reprint_on_resize,sync_block=300"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "12"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH"] = "158"
        if let returnAfterMilliseconds {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_RECONNECT_RETURN_MS"] = "\(returnAfterMilliseconds)"
        }
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Every event the app logged, for whoever reads a failure.
    @MainActor
    private func attachLogEvents() {
        let events = XCTAttachment(
            string: (app.descendants(matching: .any)["terminal.log.events"].firstMatch.value as? String) ?? ""
        )
        events.name = "log-events"
        events.lifetime = .keepAlways
        add(events)
    }

    /// The pane's history comes back late after a reconnect, so the lines the pane was scrolled to aren't there
    /// when the new terminal first draws: the last screen stays until they are, so the user sees those lines
    /// first and no jump to them.
    @MainActor
    func testAReconnectKeepsTheLastScreenUntilTheScrolledLinesComeBack() throws {
        try assertReconnectKeepsTheScrolledLines(printedWhileAway: 0, disturbed: true, historyComesLate: true)
    }

    /// A reconnect brings back at least 5,000 rows of a long history (8,000 printed lines), not the one or two
    /// thousand the old limits kept.
    @MainActor
    func testAReconnectKeepsFiveThousandRowsOfHistory() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "8000"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "16"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        let position = app.otherElements["terminal.scroll.position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 10))

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        // "rows above the bottom/rows|top row": the rows the reconnected pane holds.
        let deadline = Date().addingTimeInterval(10)
        var rows = 0
        var shown = ""
        repeat {
            shown = position.value as? String ?? ""
            let counts = (shown.split(separator: "|").first ?? "").split(separator: "/").compactMap { Int($0) }
            rows = counts.count == 2 ? counts[1] : 0
            if rows >= 5_000 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        attach(app.screenshot(), named: "after-\(shown)")
        XCTAssertGreaterThanOrEqual(rows, 5_000, "rows after the reconnect: \(shown)")
    }

    /// A second finger's tap on the scroll to bottom button while the first is still dragging the pane takes it
    /// to the bottom, and the drag, which goes on after the tap, doesn't carry it back up.
    @MainActor
    func testScrollToBottomTapDuringADragGoesToTheBottom() throws {
        let (terminal, button) = try launchScrolledUpSimulatedPane()
        let target = CGPoint(x: button.frame.midX, y: button.frame.midY)

        let frame = terminal.frame
        let start = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.2)
        try TouchPath.play([
            TouchPath.Touch(start: start, segments: [
                .move(to: CGPoint(x: start.x, y: start.y + 120), over: 0.4),
                .hold(0.6),
                .move(to: CGPoint(x: start.x, y: start.y + 160), over: 0.3),
                .hold(0.2),
            ]),
            TouchPath.Touch(start: target, delay: 0.5, segments: [.hold(0.05)]),
        ])

        XCTAssertTrue(button.waitForNonExistence(timeout: 2), "the pane did not stay at the bottom")
        attach(app.screenshot(), named: "after-drag-tap")
    }

    /// Scrolled up, bringing the keyboard up takes the pane back to its cursor, and it is still there once the
    /// keyboard is up.
    @MainActor
    func testShowingTheKeyboardWhileScrolledUpGoesToTheCursor() throws {
        let (_, button) = try launchScrolledUpSimulatedPane()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(button.exists, "the pane didn't stay scrolled up")

        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard didn't come up")
        XCTAssertTrue(button.waitForNonExistence(timeout: 2), "the pane stayed scrolled up")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(button.exists, "the pane went back up after the keyboard rose")
        attach(app.screenshot(), named: "keyboard-up-at-the-cursor")
    }

    /// Scrolled up, opening the composer (and its keyboard coming up) keeps the pane where it is: the user may be
    /// reading what they reply to. Only the terminal's own keyboard goes to the cursor, and a send to the bottom.
    @MainActor
    func testOpeningTheComposerWhileScrolledUpKeepsThePlace() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        let (terminal, button) = try launchScrolledUpSimulatedPane()
        let position = app.otherElements["terminal.scroll.position"].firstMatch
        let before = try swipeIntoHistory(terminal, position: position)
        XCTAssertGreaterThan(before.split(separator: "/").first.flatMap { Int($0) } ?? 0, 0, before)

        app.buttons["terminal.composer.toggle"].tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let opened = position.value as? String
        attach(app.screenshot(), named: "composer-open-\(opened ?? "?")")
        XCTAssertEqual(opened, before, "opening the composer moved the pane")

        field.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the composer's keyboard didn't come up")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let typing = position.value as? String
        attach(app.screenshot(), named: "composer-keyboard-\(typing ?? "?")")
        XCTAssertEqual(typing, before, "the composer's keyboard moved the pane")
        XCTAssertTrue(button.exists, "the pane isn't scrolled up with the composer's keyboard up")
    }

    /// With the terminal's keyboard already up, scrolling up and then opening the composer (the keyboard handed over
    /// to it) keeps the pane where it is too.
    @MainActor
    func testOpeningTheComposerWithTheKeyboardUpWhileScrolledUpKeepsThePlace() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        let (terminal, button) = try launchScrolledUpSimulatedPane()
        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard didn't come up")
        XCTAssertTrue(button.waitForNonExistence(timeout: 3), "the keyboard didn't go to the cursor")
        terminal.swipeDown(velocity: .slow)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "scrolling up with the keyboard up did not show the button")
        let position = app.otherElements["terminal.scroll.position"].firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let before = try XCTUnwrap(position.value as? String)

        app.buttons["terminal.composer.toggle"].tap()
        XCTAssertTrue(app.textViews["terminal.composer.field"].waitForExistence(timeout: 3))
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard went away")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let after = position.value as? String
        attach(app.screenshot(), named: "composer-handover-\(after ?? "?")")
        XCTAssertEqual(after, before, "opening the composer moved the pane")
        XCTAssertTrue(button.exists, "the pane isn't scrolled up with the composer open")
    }

    /// Settings' solid backdrop experiment covers the terminal under the keyboard, from the keyboard's top to the
    /// screen's bottom edge, only while it is on and the keyboard is up.
    @MainActor
    func testTheSolidKeyboardBackdropCoversOnlyWithTheKeyboardUpAndTheExperimentOn() throws {
        let cover = app.descendants(matching: .any)["terminal.keyboard-backdrop"].firstMatch
        let keyboardButton = app.buttons["terminal.keyboard"]

        // Off, as it starts: nothing with the keyboard up.
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        keyboardButton.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard didn't come up")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(cover.exists, "covered with the experiment off")
        app.terminate()

        app.launchArguments += ["-\(GhosttyKeyboardBackdropExperimentKey.key)", "YES"]
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(cover.exists, "covered with the keyboard down")

        keyboardButton.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard didn't come up")
        XCTAssertTrue(cover.waitForExistence(timeout: 3), "not covered with the keyboard up and the experiment on")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let keyboard = app.keyboards.firstMatch.frame
        XCTAssertEqual(cover.frame.maxY, app.frame.maxY, accuracy: 1, "the cover doesn't reach the screen's bottom: \(cover.frame)")
        // XCUITest's keyboard starts at its keys, a little below the keyboard's top edge.
        let toolbar = app.buttons["terminal.toolbar-key.0"].frame
        XCTAssertGreaterThanOrEqual(cover.frame.minY, toolbar.maxY - 1, "the cover is over the toolbar: \(cover.frame) toolbar \(toolbar)")
        XCTAssertLessThanOrEqual(cover.frame.minY, keyboard.minY, "the cover starts below the keys: \(cover.frame) keyboard \(keyboard)")
        attach(app.screenshot(), named: "keyboard-backdrop-on")

        keyboardButton.tap()
        XCTAssertTrue(cover.waitForNonExistence(timeout: 3), "still covered with the keyboard down")
    }

    /// In a zoomed window, a pane sent to its bottom is still there after switching to the other pane and back,
    /// though each switch moves the zoom and resizes both panes.
    @MainActor
    func testAZoomedPaneKeepsItsBottomAcrossAPaneSwitch() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "2000"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        terminal.swipeDown(velocity: .slow)
        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "scrolling up did not show the button")
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 2), "the pane did not go to the bottom")

        goToPane(at: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach(app.screenshot(), named: "other-pane")
        goToPane(at: 0)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach(app.screenshot(), named: "back")
        XCTAssertFalse(button.exists, "the pane came back scrolled up from its bottom")
    }

    /// Holding the keyboard's space bar and sliding sends arrows the same way. iOS reports a cursor point rather than
    /// the thumb, so this checks the direction and that the slide steps, not an exact count.
    @MainActor
    func testLiveSpaceBarFollowSendsArrowsWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("follow-space")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        sendTerminalCommand(arrowKeyCollector(name: "SPACE", passes: "r >= 3 && l + u + d == 0"))
        let space = app.keyboards.keys["space"].firstMatch
        XCTAssertTrue(space.waitForExistence(timeout: 8))
        let start = CGPoint(x: space.frame.midX, y: space.frame.midY)
        try TouchPath.play(from: start, [
            .hold(1.0),
            .move(to: CGPoint(x: start.x + 8 * Self.columnTravel, y: start.y), over: 0.4),
            .hold(0.6),
        ])

        RunLoop.current.run(until: Date().addingTimeInterval(4))
        recordLiveTmuxPaneCaptureExpectation(
            sessionName: sessionName,
            paneIndex: 1,
            marker: "VOICEMUX_SPACE_OK"
        )
    }

    /// The app sends one arrow per this much travel, sideways and up or down: two columns, two rows.
    private static let columnTravel: CGFloat = 15.6
    private static let rowTravel: CGFloat = 32

    /// A program for the pane that reads arrow keys for as long as they keep coming and prints a dot for each, as a
    /// list redraws its selection. When the keys stop it prints VOICEMUX_<name>_D…_U…_L…_R…_SPAN… (milliseconds from the
    /// first key to the last), and VOICEMUX_<name>_OK when `passes`, a zsh arithmetic test over d, u, l, r and span,
    /// holds. The typed command stays in the pane the harness checks, so the marker is built at run time and the
    /// command's own text can't satisfy the check.
    private func arrowKeyCollector(name: String, passes: String) -> String {
        let script = [
            #"zmodload zsh/datetime"#,
            #"tty=/dev/tty"#,
            #"saved=$(stty -g <$tty) || exit"#,
            #"trap "stty $saved <$tty" EXIT"#,
            #"stty raw -echo <$tty"#,
            #"d=0 u=0 l=0 r=0 first= last= wait=30"#,
            #"while :; do chunk=; IFS= read -r -k 3 -t $wait chunk <$tty || break; t=$EPOCHREALTIME; case ${chunk[3]} in A) (( u++ ));; B) (( d++ ));; C) (( r++ ));; D) (( l++ ));; esac; [[ -z $first ]] && first=$t; last=$t; printf . >$tty; wait=2.5; done"#,
            #"stty $saved <$tty; trap - EXIT"#,
            #"span=0; [[ -n $first ]] && span=$(( (last - first) * 1000 )); span=${span%.*}"#,
            "print -r -- VOICEMUX_\(name)_D${d}_U${u}_L${l}_R${r}_SPAN${span}",
            "if (( \(passes) )); then ok=O; ok+=K; print -r -- VOICEMUX_\(name)_$ok; fi",
        ].joined(separator: "; ")
        return "zsh -fc '\(script)'"
    }

    func testLiveTmuxPrefixEntersCopyModeWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("copy-mode")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)
        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)

        sendTerminalCommand("clear; printf 'VOICEMUX_COPY_MODE_READY\\n'")
        hideKeyboardIfPresent()

        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))

        let ctrl = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(ctrl.waitForExistence(timeout: 5))
        ctrl.tap()
        waitForLiveTerminalInputReady(timeout: 10)
        app.typeText("b")
        app.typeText("[")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        recordLiveTmuxPaneModeExpectation(sessionName: sessionName, paneIndex: 1, expectedInMode: true)
    }

    func testLiveWarmSSHRootReuseWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("warm")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)

        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)
        closeActiveSessionFromLibraryIfPossible()

        openFirstSavedSession()
        waitForLiveTerminalReady(timeout: 90)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    func testLiveLibraryPrewarmedSSHRootWhenConfigured() throws {
        let sessionName = try generatedLiveLatencySessionName("prewarm")
        defer {
            cleanupGeneratedLiveLatencySessionIfPossible(sessionName)
        }

        try launchLiveSSHAppIfConfigured(traceRuntime: true, sessionNameOverride: sessionName)

        let savedSession = app.descendants(matching: .any)
            .matching(identifier: "library.session.resume")
            .firstMatch
        XCTAssertTrue(savedSession.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))

        savedSession.tap()
        waitForLiveTerminalReady(timeout: 90)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    private func cleanupGeneratedLiveLatencySessionIfPossible(_ sessionName: String) {
        guard sessionName.hasPrefix("voicemux-latency-") else { return }

        closeActiveSessionFromLibraryIfPossible()
    }

    private func generatedLiveLatencySessionName(_ purpose: String) throws -> String {
        try requireLiveSSHConfigurationExists()
        let manifestPath = try liveGeneratedSessionManifestPath()

        if let assigned = liveHarnessTestValue("session") {
            XCTAssertTrue(
                assigned.range(
                    of: #"^voicemux-latency-[A-Za-z0-9._-]+$"#,
                    options: .regularExpression
                ) != nil,
                "Refusing to use non-allowlisted harness-assigned live tmux session \(assigned)."
            )
            recordGeneratedLiveLatencySession(assigned, manifestPath: manifestPath)
            return assigned
        }

        let safePurpose = purpose.replacingOccurrences(
            of: #"[^A-Za-z0-9._-]"#,
            with: "-",
            options: .regularExpression
        )
        let sessionName = "voicemux-latency-\(safePurpose)-\(UUID().uuidString.prefix(8))"
        recordGeneratedLiveLatencySession(sessionName, manifestPath: manifestPath)
        return sessionName
    }

    private func liveGeneratedSessionManifestPath() throws -> String {
        guard liveCleanupHarnessEnabled(), let path = liveHarnessTestRecordPath("sessions") else {
            throw LiveSSHCleanupHarnessError(
                description: "Live SSH UI tests that create voicemux-latency-* tmux sessions must run through scripts/voicemux_live_ui_test_with_cleanup.sh; refusing to create a remote tmux session without remote kill-session cleanup."
            )
        }

        return path
    }

    private func liveCleanupHarnessEnabled() -> Bool {
        liveCleanupHarnessFieldsIfEnabled() != nil
    }

    /// The cleanup harness gives each run its own directory, which reaches the
    /// test runner as TEST_RUNNER_VOICEMUX_LIVE_RUN_DIR. It holds the harness
    /// marker and each test's records.
    private var liveHarnessRunDirectory: URL? {
        liveHarness.runDirectory
    }

    private func liveCleanupHarnessFieldsIfEnabled() -> [String: String]? {
        liveHarness.fieldsIfEnabled()
    }

    private func liveCleanupHarnessOverride(_ key: String) -> String? {
        if let value = ProcessInfo.processInfo.environment[key] {
            return value
        }
        return liveCleanupHarnessFieldsIfEnabled()?[key]
    }

    /// The live SSH configuration file the cleanup harness was given.
    private func liveSSHConfigurationPath() throws -> String {
        guard liveHarnessRunDirectory != nil else {
            throw XCTSkip("Run live SSH UI tests through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        guard let path = liveCleanupHarnessFieldsIfEnabled()?["config"] else {
            throw LiveSSHCleanupHarnessError(
                description: "The live UI test cleanup harness marker is missing, stale or has no config."
            )
        }
        return path
    }

    private func requireLiveSSHConfigurationExists() throws {
        _ = try liveSSHConfigurationPath()
    }

    private func liveAgentTUISessionName() throws -> String {
        try requireLiveSSHConfigurationExists()
        guard let sessionName = liveCleanupHarnessOverride("VOICEMUX_LIVE_AGENT_TUI_SESSION") else {
            let description = "Set VOICEMUX_LIVE_AGENT_TUI_SESSION to an existing two-pane tmux session running real agent TUIs."
            if liveCleanupHarnessEnabled() {
                throw LiveSSHCleanupHarnessError(description: description)
            }
            throw XCTSkip(description)
        }
        guard sessionName.range(
            of: #"^[A-Za-z0-9._-]+$"#,
            options: .regularExpression
        ) != nil else {
            throw LiveSSHCleanupHarnessError(
                description: "Refusing unsafe agent TUI tmux session name \(sessionName)."
            )
        }
        return sessionName
    }

    private func requireLivePreparedFixture(_ fixtureName: String) throws {
        guard liveHarnessTestValue("fixture") == fixtureName else {
            throw XCTSkip("Run this live SSH UI test through scripts/voicemux_live_ui_test_with_cleanup.sh so it can prepare the \(fixtureName) tmux fixture.")
        }
    }

    /// XCTest names a test "-[VoiceMuxUITests.VoiceMuxAppUITests testLiveExample]".
    private var liveHarnessTestMethod: String {
        liveHarness.testMethod
    }

    /// The cleanup harness assigns values to individual tests, such as a
    /// prepared fixture's tmux session, as `<field>.<test method>=<value>`
    /// marker lines, so tests sharing one xcodebuild run never share them.
    private func liveHarnessTestValue(_ field: String) -> String? {
        liveCleanupHarnessFieldsIfEnabled()?["\(field).\(liveHarnessTestMethod)"]
    }

    /// Each test records its generated tmux sessions and tmux expectations in
    /// its own files, which the cleanup harness checks and cleans up as soon
    /// as the test ends.
    private func liveHarnessTestRecordPath(_ kind: String) -> String? {
        liveHarness.recordPath(kind)
    }

    private func recordGeneratedLiveLatencySession(_ sessionName: String, manifestPath: String) {
        XCTAssertTrue(
            sessionName.range(
                of: #"^voicemux-latency-[A-Za-z0-9._-]+$"#,
                options: .regularExpression
            ) != nil,
            "Refusing to record non-allowlisted generated live tmux session \(sessionName)."
        )

        do {
            try liveHarness.append("\(sessionName)\n", to: manifestPath)
        } catch {
            XCTFail("Failed to record generated live tmux session \(sessionName): \(error)")
        }
    }

    private func recordLiveTmuxPaneCountExpectation(sessionName: String, expectedCount: Int) {
        XCTAssertGreaterThanOrEqual(expectedCount, 0)
        recordLiveTmuxExpectation(fields: ["pane-count", sessionName, "\(expectedCount)"])
    }

    private func recordLiveTmuxPaneModeExpectation(
        sessionName: String,
        paneIndex: Int,
        expectedInMode: Bool
    ) {
        XCTAssertGreaterThan(paneIndex, 0)
        recordLiveTmuxExpectation(fields: [
            "pane-mode",
            sessionName,
            "\(paneIndex)",
            expectedInMode ? "1" : "0",
        ])
    }

    private func recordLiveTmuxWindowCountExpectation(sessionName: String, expectedCount: Int) {
        XCTAssertGreaterThanOrEqual(expectedCount, 0)
        recordLiveTmuxExpectation(fields: ["window-count", sessionName, "\(expectedCount)"])
    }

    private func recordLiveTmuxWindowPaneCountExpectation(
        sessionName: String,
        windowIndex: Int,
        expectedCount: Int
    ) {
        XCTAssertGreaterThan(windowIndex, 0)
        XCTAssertGreaterThanOrEqual(expectedCount, 0)
        recordLiveTmuxExpectation(fields: ["window-pane-count", sessionName, "\(windowIndex)", "\(expectedCount)"])
    }

    /// The harness checks the marker after the test ends. By default it must
    /// still be on screen; `includingHistory` also accepts the pane's
    /// scrollback, for markers that later output may scroll away.
    private func recordLiveTmuxPaneCaptureExpectation(
        sessionName: String,
        paneIndex: Int,
        marker: String,
        includingHistory: Bool = false
    ) {
        XCTAssertGreaterThan(paneIndex, 0)
        XCTAssertTrue(
            marker.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
            "Refusing to record unsafe tmux capture marker \(marker)."
        )
        let kind = includingHistory ? "pane-index-history-contains" : "pane-index-contains"
        recordLiveTmuxExpectation(fields: [kind, sessionName, "\(paneIndex)", marker])
    }

    private func recordLiveTmuxWindowCaptureExpectation(
        sessionName: String,
        windowIndex: Int,
        marker: String
    ) {
        XCTAssertGreaterThan(windowIndex, 0)
        XCTAssertTrue(
            marker.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
            "Refusing to record unsafe tmux capture marker \(marker)."
        )
        recordLiveTmuxExpectation(fields: ["window-index-contains", sessionName, "\(windowIndex)", marker])
    }

    private func recordLiveTmuxWindowPaneCaptureExpectation(
        sessionName: String,
        windowIndex: Int,
        paneIndex: Int,
        marker: String
    ) {
        XCTAssertGreaterThan(windowIndex, 0)
        XCTAssertGreaterThan(paneIndex, 0)
        XCTAssertTrue(
            marker.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
            "Refusing to record unsafe tmux capture marker \(marker)."
        )
        recordLiveTmuxExpectation(fields: [
            "window-pane-index-contains",
            sessionName,
            "\(windowIndex).\(paneIndex)",
            marker,
        ])
    }

    private func recordLiveTmuxExpectation(fields: [String]) {
        guard let manifestPath = liveHarnessTestRecordPath("expectations") else {
            XCTFail("Live tmux expectations need the cleanup harness's run directory.")
            return
        }

        for field in fields {
            XCTAssertFalse(field.contains("\t"), "Live tmux expectation fields cannot contain tabs.")
            XCTAssertFalse(field.contains("\n"), "Live tmux expectation fields cannot contain newlines.")
        }

        do {
            try liveHarness.append("\(fields.joined(separator: "\t"))\n", to: manifestPath)
        } catch {
            XCTFail("Failed to record live tmux expectation \(fields): \(error)")
        }
    }

    private func closeActiveSessionFromLibraryIfPossible() {
        if let homeButton = optionalTerminalHomeButton(timeout: 2) {
            tapTerminalHomeButton(homeButton)
        }

        let activeSession = app.buttons["library.active-session.show"].firstMatch
        guard activeSession.waitForExistence(timeout: 5) else { return }

        activeSession.swipeLeft()
        let disconnect = app.buttons["Disconnect"].firstMatch
        guard disconnect.waitForExistence(timeout: 3) else { return }

        disconnect.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    @discardableResult
    func waitForKeyboardPresence(
        _ expected: Bool,
        label: String,
        timeout: TimeInterval = 3,
        pollInterval: TimeInterval = 0.01,
        stableFor minimumStableDuration: TimeInterval = 0
    ) -> TimeInterval? {
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        let keyboard = app.keyboards.firstMatch
        var matchingSince: Date?

        repeat {
            if isSoftwareKeyboardOnScreen(keyboard) == expected {
                let now = Date()
                matchingSince = matchingSince ?? now
                if let matchingSince,
                   now.timeIntervalSince(matchingSince) >= minimumStableDuration {
                    let elapsed = now.timeIntervalSince(start)
                    print("VoiceMux UI perf keyboard.\(expected ? "visible" : "hidden") label=\"\(label)\" elapsed_ms=\(String(format: "%.3f", elapsed * 1000))")
                    return elapsed
                }
            } else {
                matchingSince = nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(pollInterval))
        } while Date() < deadline

        XCTFail("Timed out waiting for keyboard \(expected ? "visible" : "hidden") during \(label)")
        return nil
    }

    /// Whether the terminal holds first responder, as the screen's keyboard marker reports it.
    private func waitForTerminalFirstResponder(_ expected: Bool, timeout: TimeInterval = 5) -> Bool {
        let marker = app.otherElements["terminal.keyboard.continuity"]
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let value = marker.value as? String, value.contains("firstResponder=\(expected);") { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        return false
    }

    private func waitForKeyboardContinuity(
        owner expectedOwner: String,
        timeout: TimeInterval = 3,
        pollInterval: TimeInterval = 0.01
    ) -> (
        owner: String,
        willHideCount: Int,
        liveViewport: String,
        effectiveViewport: String,
        bottomChrome: String,
        safeAreaBottom: String,
        transitionActive: Bool,
        awaitingSystemKeyboard: Bool
    )? {
        let marker = app.otherElements["terminal.keyboard.continuity"]
        let deadline = Date().addingTimeInterval(timeout)

        repeat {
            if marker.exists,
               let value = marker.value as? String,
               let state = keyboardContinuityState(from: value),
               state.owner == expectedOwner,
               !state.transitionActive,
               !state.awaitingSystemKeyboard {
                return state
            }
            RunLoop.current.run(until: Date().addingTimeInterval(pollInterval))
        } while Date() < deadline

        XCTFail("Timed out waiting for keyboard owner \(expectedOwner)")
        return nil
    }

    private func keyboardContinuityState(
        from value: String
    ) -> (
        owner: String,
        willHideCount: Int,
        liveViewport: String,
        effectiveViewport: String,
        bottomChrome: String,
        safeAreaBottom: String,
        transitionActive: Bool,
        awaitingSystemKeyboard: Bool
    )? {
        var fields: [String: String] = [:]
        for field in value.split(separator: ";") {
            let parts = field.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            fields[String(parts[0])] = String(parts[1])
        }
        guard let owner = fields["owner"],
              let willHide = fields["willHide"],
              let willHideCount = Int(willHide),
              let liveViewport = fields["liveViewport"],
              let effectiveViewport = fields["effectiveViewport"],
              let bottomChrome = fields["bottomChrome"],
              let safeAreaBottom = fields["safeAreaBottom"],
              let transitionActive = fields["transitionActive"].flatMap(Bool.init),
              let awaitingSystemKeyboard = fields["awaitingSystemKeyboard"].flatMap(Bool.init)
        else { return nil }
        return (
            owner,
            willHideCount,
            liveViewport,
            effectiveViewport,
            bottomChrome,
            safeAreaBottom,
            transitionActive,
            awaitingSystemKeyboard
        )
    }

    private func selectToolbarKey(_ title: String) {
        let option = app.collectionViews.buttons[title].firstMatch
        var swipes = 0
        while !(option.waitForExistence(timeout: 1) && option.isHittable), swipes < 3 {
            app.collectionViews.firstMatch.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(option.isHittable)
        option.tap()
    }

    /// Presses the first key for each duration and notes whether Shortcuts opened, closing it again each time.
    private func sweepFirstKeyHold(_ durations: [Double]) -> [String] {
        let first = app.buttons["terminal.toolbar-key.0"]
        var lines: [String] = []
        for duration in durations {
            first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: duration)
            let opened = app.buttons["terminal.shortcuts.settings"].waitForExistence(timeout: 0.8)
            lines.append(String(format: "%.2f s: %@", duration, opened ? "opened" : "no"))
            if opened {
                app.otherElements["terminal.screen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
                _ = app.buttons["terminal.shortcuts.settings"].waitForNonExistence(timeout: 2)
            } else if first.value as? String == "Armed" {
                first.tap()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        return lines
    }

    /// How far `element` moves sideways from where it first shows, sampled for `duration` seconds.
    private func sideTravel(of element: XCUIElement, for duration: TimeInterval) -> CGFloat {
        var rest: CGFloat?
        var travel: CGFloat = 0
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            guard element.exists else { continue }
            let x = element.frame.minX
            if let rest {
                travel = max(travel, abs(x - rest))
            } else {
                rest = x
            }
        }
        XCTAssertNotNil(rest, "\(element) never showed")
        return travel
    }

    /// A quick flick from the key's centre. It stops short of the screen's edge: the first key sits near it, and a
    /// drag that runs off the screen doesn't always reach the scroll view.
    /// Six keys a page on this phone; the second page leads with the modifiers.
    static let twoPagesOfToolbarKeys = "control,escape,tab,enter,home,pageDown,shiftTab,shift,alt,enter,home,pageUp"

    private func launchWithTwoPagesOfToolbarKeys() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TOOLBAR_KEYS"] = Self.twoPagesOfToolbarKeys
        launchSeededSimulatorTerminal()
    }

    /// A swipe to the left starts on the key's right side, so one from the leftmost key still travels about 50 points
    /// before the screen's edge: a shorter synthesized flick sometimes reached the scroll view too slow to turn the page.
    private func swipeToolbarKeys(from key: XCUIElement, toLeft: Bool) {
        let start = key.coordinate(withNormalizedOffset: CGVector(dx: toLeft ? 0.9 : 0.5, dy: 0.5))
        let startX = key.frame.minX + key.frame.width * (toLeft ? 0.9 : 0.5)
        let distance = toLeft ? min(90, startX - 2) : 90
        let end = start.withOffset(CGVector(dx: toLeft ? -distance : distance, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// XCUITest counts a key clipped by the key group as hittable, so a key is on show when its centre is
    /// inside the group.
    private func isOnShownKeyPage(_ key: XCUIElement) -> Bool {
        let group = app.scrollViews["terminal.toolbar-keys"]
        guard key.exists, group.exists else { return false }
        return group.frame.contains(CGPoint(x: key.frame.midX, y: key.frame.midY))
    }

    /// The first key of the second page. A page holds as many keys as the group's width fits, which changes with
    /// the phone and with what else the toolbar shows; Shift and Alt (keys 7 and 8) must be on the second page.
    private func secondKeyPageStart(_ keys: [XCUIElement]) -> Int {
        guard let second = keys.firstIndex(where: { !isOnShownKeyPage($0) }) else {
            XCTFail("Every key fits on the first page")
            return keys.count - 1
        }
        XCTAssertLessThanOrEqual(second, 7, "Shift and Alt must be on the second page")
        return second
    }

    private func waitUntilOnShownPage(_ key: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isOnShownKeyPage(key) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    private func launchLiveSSHAppIfConfigured(
        traceRuntime: Bool = false,
        sessionNameOverride: String? = nil
    ) throws {
        let configurationPath = try liveSSHConfigurationPath()
        let configuration = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: configurationPath))
        )
        let displayName = configuration.displayName ?? "Live SSH"
        let sessionName = sessionNameOverride ?? configuration.sessionName ?? "voicemux-live-e2e"

        app.launchEnvironment["VOICEMUX_DEBUG_SEED_CONNECTION"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_NAME"] = displayName
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = configuration.host
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_PORT"] = configuration.port ?? "22"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_USERNAME"] = configuration.username
        if let tmuxExecutablePath = configuration.tmuxExecutablePath {
            app.launchEnvironment["VOICEMUX_DEBUG_TMUX_EXECUTABLE_PATH"] = tmuxExecutablePath
        }
        // XCTest records the launch environment in the result bundle, so the
        // app reads the password or private key from the file itself.
        app.launchEnvironment["VOICEMUX_DEBUG_CREDENTIALS_FILE"] = configurationPath
        app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = sessionName
        app.launchEnvironment["VOICEMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        if traceRuntime {
            app.launchEnvironment["VOICEMUX_TRACE_FLOWS"] = "1"
            app.launchEnvironment["VOICEMUX_TRACE_LATENCY"] = "1"
            app.launchEnvironment["VOICEMUX_TRACE_PERF"] = "1"
            app.launchEnvironment["VOICEMUX_TRACE_TMUX_VIEWPORT"] = "1"
            app.launchEnvironment["GHOSTTY_TRACE_SURFACE_INIT"] = "1"
        }
        forwardTraceEnvironment()
        launchedLiveSSHApp = true
        app.launch()
    }

    private func forwardTraceEnvironment() {
        let processEnvironment = ProcessInfo.processInfo.environment
        let harnessFields = liveCleanupHarnessFieldsIfEnabled()
        for key in [
            "VOICEMUX_TRACE_FLOWS",
            "VOICEMUX_TRACE_PERF",
            "VOICEMUX_TRACE_LATENCY",
            "VOICEMUX_TRACE_GHOSTTY_IO",
            "VOICEMUX_TRACE_GHOSTTY_DIAGNOSTICS",
            "VOICEMUX_TRACE_TMUX_VIEWPORT",
            "VOICEMUX_TRACE_TMUX_VIEWPORT_FULL",
            "GHOSTTY_TRACE_SURFACE_INIT",
            "GHOSTTY_TRACE_FRAME_COMPLETION",
            "VOICEMUX_DEBUG_LATENCY_PROBE",
            "VOICEMUX_DEBUG_LATENCY_PROBE_DELAY_MS",
            "VOICEMUX_SCROLL_PRECISE_GAIN",
        ] {
            guard let value = processEnvironment[key] ?? harnessFields?[key] else {
                continue
            }
            app.launchEnvironment[key] = value
        }
    }

    /// `expectedHostKey` stands in for the cleanup harness's when the test runs without it.
    private func waitForLiveTerminalReady(timeout: TimeInterval, expectedHostKey: String? = nil) {
        let deadline = Date().addingTimeInterval(timeout)
        let readyStatus = app.staticTexts["terminal.status.ready"]
        let inheritedReadyStatus = app.staticTexts
            .matching(identifier: "terminal.screen")
            .matching(NSPredicate(format: "label == %@", "terminal ready"))
            .firstMatch
        let failedStatuses = app.staticTexts.matching(identifier: "terminal.status.failed")

        while Date() < deadline {
            if readyStatus.exists || inheritedReadyStatus.exists {
                return
            }

            if failedStatuses.firstMatch.exists {
                // The host-key panel is a failed status, so it's checked once one is seen: a check made
                // before can miss a panel that appears just after it.
                if trustExpectedUnknownLiveHostKeyIfNeeded(expectedHostKey: expectedHostKey)
                    || startLiveSessionIfNeeded() {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                    continue
                }
                let messages = failedStatuses.allElementsBoundByIndex
                    .map { $0.label }
                    .filter { !$0.isEmpty }
                XCTFail(
                    messages.isEmpty
                        ? "Live SSH terminal failed before becoming ready."
                        : messages.joined(separator: " / ")
                )
                return
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        XCTFail("Timed out waiting for a live SSH terminal to become ready.")
    }

    /// A test's own session doesn't exist until the test starts it: its saved session opens as ended, and Restart
    /// starts it, once.
    private func startLiveSessionIfNeeded() -> Bool {
        guard !startedLiveSession, app.staticTexts["Session Ended"].exists else { return false }
        // The panel's identifier covers its buttons, so the button is found by its title.
        let restart = app.buttons["Restart"]
        guard restart.exists else { return false }
        restart.tap()
        startedLiveSession = true
        return true
    }

    private func trustExpectedUnknownLiveHostKeyIfNeeded(expectedHostKey: String? = nil) -> Bool {
        let verifyTitle = app.staticTexts["Verify Server"]
        guard verifyTitle.exists else { return false }
        guard let expectedHostKey = expectedHostKey ?? liveCleanupHarnessFieldsIfEnabled()?["expectedHostKey"] else {
            XCTFail("Live SSH host-key verification requires the cleanup harness's expected host key.")
            return false
        }

        let failureLabels = app.staticTexts
            .matching(identifier: "terminal.status.failed")
            .allElementsBoundByIndex
            .map { $0.label }
        guard failureLabels.contains(expectedHostKey) else {
            XCTFail(
                "Refusing live SSH host trust because VoiceMux did not display the expected fingerprint."
            )
            return false
        }
        if acceptedExpectedLiveHostKey {
            return true
        }

        let identifiedTrustButton = app.buttons["terminal.status.hostKey.updateTrust"]
        let trustButton = identifiedTrustButton.exists
            ? identifiedTrustButton
            : app.buttons["Trust Server"]
        guard trustButton.waitForExistence(timeout: 2) else {
            XCTFail("Expected the Trust Server action for a verified unknown host key.")
            return false
        }
        trustButton.tap()
        acceptedExpectedLiveHostKey = true
        return true
    }

    private func assertLiveTerminalScreenshotContainsRenderedContent(
        minDistinctColors: Int = 8,
        minNonBackgroundPixels: Int = 2_500,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(8)
        var lastScreenshot: XCUIScreenshot?
        var lastStats: (distinctColors: Int, nonBackgroundPixels: Int)?

        while Date() < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            lastScreenshot = screenshot

            guard let stats = liveTerminalRenderedPixelStats(screenshot: screenshot) else {
                XCTFail("Unable to inspect live terminal screenshot.", file: file, line: line)
                return
            }
            lastStats = stats

            if stats.distinctColors > minDistinctColors && stats.nonBackgroundPixels > minNonBackgroundPixels {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = "live-terminal-render-check"
                attachment.lifetime = .keepAlways
                add(attachment)
                return
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        if let lastScreenshot {
            let attachment = XCTAttachment(screenshot: lastScreenshot)
            attachment.name = "live-terminal-render-check"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let statsSummary = lastStats.map {
            " distinctColors=\($0.distinctColors) nonBackgroundPixels=\($0.nonBackgroundPixels)"
        } ?? ""

        XCTFail(
            "Live terminal screenshot is visually flat; expected rendered terminal text or glyph variation with at least \(minDistinctColors) distinct colors and \(minNonBackgroundPixels) non-background pixels.\(statsSummary)",
            file: file,
            line: line
        )
    }

    private func waitForStableLiveTerminalScreenshot(
        minDistinctColors: Int = 8,
        minNonBackgroundPixels: Int = 2_500,
        stablePixelDifferenceLimit: Int = 1_500,
        timeout: TimeInterval = 8,
        attachmentName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIScreenshot? {
        let deadline = Date().addingTimeInterval(timeout)
        var previous: XCUIScreenshot?
        var lastScreenshot: XCUIScreenshot?
        var lastStats: (distinctColors: Int, nonBackgroundPixels: Int)?
        var lastDifference: Int?

        while Date() < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            lastScreenshot = screenshot

            guard let stats = liveTerminalRenderedPixelStats(screenshot: screenshot) else {
                XCTFail("Unable to inspect live terminal screenshot.", file: file, line: line)
                return nil
            }
            lastStats = stats

            if let previous {
                lastDifference = liveTerminalPixelDifference(before: previous, after: screenshot)
            }

            if
                stats.distinctColors > minDistinctColors,
                stats.nonBackgroundPixels > minNonBackgroundPixels,
                let difference = lastDifference,
                difference <= stablePixelDifferenceLimit
            {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = attachmentName
                attachment.lifetime = .keepAlways
                add(attachment)
                return screenshot
            }

            previous = screenshot
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        if let lastScreenshot {
            let attachment = XCTAttachment(screenshot: lastScreenshot)
            attachment.name = attachmentName
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let statsSummary = lastStats.map {
            " distinctColors=\($0.distinctColors) nonBackgroundPixels=\($0.nonBackgroundPixels)"
        } ?? ""
        let differenceSummary = lastDifference.map { " pixelDifference=\($0)" } ?? ""

        XCTFail(
            "Live terminal screenshot did not settle before timeout.\(statsSummary)\(differenceSummary)",
            file: file,
            line: line
        )
        return nil
    }

    private func liveTerminalRenderedPixelStats(
        screenshot: XCUIScreenshot
    ) -> (distinctColors: Int, nonBackgroundPixels: Int)? {
        guard let snapshot = liveTerminalContentPixels(screenshot: screenshot) else { return nil }
        return pixelStats(snapshot)
    }

    private func waitForRenderedPreviewContent(
        _ element: XCUIElement,
        timeout: TimeInterval = 8,
        attachmentName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIScreenshot? {
        let deadline = Date().addingTimeInterval(timeout)
        var lastScreenshot: XCUIScreenshot?
        var lastStats: (distinctColors: Int, nonBackgroundPixels: Int)?

        while Date() < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            lastScreenshot = screenshot
            lastStats = renderedPixelStats(screenshot: screenshot, element: element)
            if let lastStats,
               lastStats.distinctColors > 2,
               lastStats.nonBackgroundPixels > 500 {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = attachmentName
                attachment.lifetime = .keepAlways
                add(attachment)
                return screenshot
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        if let lastScreenshot {
            let attachment = XCTAttachment(screenshot: lastScreenshot)
            attachment.name = attachmentName
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let stats = lastStats.map {
            " distinctColors=\($0.distinctColors) nonBackgroundPixels=\($0.nonBackgroundPixels)"
        } ?? ""
        XCTFail("Preview content did not render before timeout.\(stats)", file: file, line: line)
        return nil
    }

    private func renderedPixelStats(
        screenshot: XCUIScreenshot,
        element: XCUIElement
    ) -> (distinctColors: Int, nonBackgroundPixels: Int)? {
        guard let cgImage = screenshot.image.cgImage,
              app.frame.width > 0,
              app.frame.height > 0
        else {
            return nil
        }
        let frame = element.frame.intersection(app.frame)
        guard !frame.isNull, frame.width > 1, frame.height > 1 else { return nil }
        let scaleX = CGFloat(cgImage.width) / app.frame.width
        let scaleY = CGFloat(cgImage.height) / app.frame.height
        let crop = CGRect(
            x: frame.minX * scaleX,
            y: frame.minY * scaleY,
            width: frame.width * scaleX,
            height: frame.height * scaleY
        )
        guard let snapshot = renderedPixels(cgImage: cgImage, crop: crop) else { return nil }
        return pixelStats(snapshot)
    }

    private func liveTerminalPixelDifference(
        before: XCUIScreenshot,
        after: XCUIScreenshot
    ) -> Int? {
        guard
            let beforeSnapshot = liveTerminalContentPixels(screenshot: before),
            let afterSnapshot = liveTerminalContentPixels(screenshot: after),
            beforeSnapshot.width == afterSnapshot.width,
            beforeSnapshot.height == afterSnapshot.height
        else {
            return nil
        }

        var changedPixels = 0
        var index = 0
        let pixelCount = beforeSnapshot.width * beforeSnapshot.height
        while index < pixelCount {
            let offset = index * 4
            let redDelta = abs(Int(beforeSnapshot.pixels[offset] / 4) - Int(afterSnapshot.pixels[offset] / 4))
            let greenDelta = abs(Int(beforeSnapshot.pixels[offset + 1] / 4) - Int(afterSnapshot.pixels[offset + 1] / 4))
            let blueDelta = abs(Int(beforeSnapshot.pixels[offset + 2] / 4) - Int(afterSnapshot.pixels[offset + 2] / 4))
            if redDelta + greenDelta + blueDelta > 3 {
                changedPixels += 1
            }
            index += 1
        }

        return changedPixels
    }

    private func liveTerminalBottomContentRatio(
        screenshot: XCUIScreenshot
    ) -> Double? {
        guard let snapshot = liveTerminalContentPixels(screenshot: screenshot) else { return nil }

        var colorCounts: [UInt32: Int] = [:]
        colorCounts.reserveCapacity(128)
        let pixelCount = snapshot.width * snapshot.height
        for index in 0..<pixelCount {
            let offset = index * 4
            colorCounts[quantizedColor(snapshot.pixels, offset: offset), default: 0] += 1
        }
        guard let background = colorCounts.max(by: { $0.value < $1.value })?.key else { return nil }

        let firstRow = snapshot.height * 3 / 4
        let regionPixelCount = snapshot.width * (snapshot.height - firstRow)
        guard regionPixelCount > 0 else { return nil }

        var contentPixels = 0
        for y in firstRow..<snapshot.height {
            for x in 0..<snapshot.width {
                let offset = (y * snapshot.width + x) * 4
                if quantizedColor(snapshot.pixels, offset: offset) != background {
                    contentPixels += 1
                }
            }
        }
        return Double(contentPixels) / Double(regionPixelCount)
    }

    private func liveTerminalContentPixels(
        screenshot: XCUIScreenshot
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let cgImage = screenshot.image.cgImage else { return nil }
        guard app.frame.width > 0, app.frame.height > 0 else { return nil }

        let terminal = app.otherElements["terminal.screen"].firstMatch
        guard terminal.exists else { return nil }

        let scaleX = CGFloat(cgImage.width) / app.frame.width
        let scaleY = CGFloat(cgImage.height) / app.frame.height
        let appFrame = app.frame
        var contentFrame = terminal.frame.intersection(appFrame)
        guard !contentFrame.isNull,
              contentFrame.width > 1,
              contentFrame.height > 1
        else {
            return nil
        }

        let topSystemChromeInset = min(64, appFrame.height * 0.08)
        let clippedMinY = max(contentFrame.minY, appFrame.minY + topSystemChromeInset)
        var clippedMaxY = contentFrame.maxY

        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            clippedMaxY = min(clippedMaxY, keyboard.frame.minY)
        }

        let keyboardChromeButton = app.buttons["terminal.keyboard"]
        if keyboardChromeButton.exists {
            clippedMaxY = min(clippedMaxY, keyboardChromeButton.frame.minY)
        }

        contentFrame = CGRect(
            x: contentFrame.minX,
            y: clippedMinY,
            width: contentFrame.width,
            height: clippedMaxY - clippedMinY
        )
        guard contentFrame.height > 1 else { return nil }

        let crop = CGRect(
            x: contentFrame.minX * scaleX,
            y: contentFrame.minY * scaleY,
            width: contentFrame.width * scaleX,
            height: contentFrame.height * scaleY
        )
        return renderedPixels(cgImage: cgImage, crop: crop)
    }

    private func assertPreviewTilesContainRenderedImages(
        tiles: [XCUIElement],
        attachmentName: String,
        minDistinctColors: Int = 8,
        minNonBackgroundPixels: Int = 2_500,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let tileIdentifiers = tiles.map { $0.identifier }
        for (identifier, tile) in zip(tileIdentifiers, tiles) {
            XCTAssertTrue(
                tile.waitForExistence(timeout: 5),
                "Missing preview tile \(identifier)",
                file: file,
                line: line
            )
        }

        let deadline = Date().addingTimeInterval(15)
        var lastScreenshot: XCUIScreenshot?
        var lastStats: [String: (distinctColors: Int, nonBackgroundPixels: Int)] = [:]

        while Date() < deadline {
            let screenshot = XCUIScreen.main.screenshot()
            lastScreenshot = screenshot

            lastStats = Dictionary(
                uniqueKeysWithValues: zip(tileIdentifiers, tiles).compactMap { identifier, tile in
                    previewTileRenderedPixelStats(screenshot: screenshot, tile: tile).map {
                        (identifier, $0)
                    }
                }
            )
            let allTilesRendered = tileIdentifiers.allSatisfy { identifier in
                guard let stats = lastStats[identifier] else { return false }
                return stats.distinctColors > minDistinctColors &&
                    stats.nonBackgroundPixels > minNonBackgroundPixels
            }
            if allTilesRendered {
                let attachment = XCTAttachment(screenshot: screenshot)
                attachment.name = "preview-render-check-\(attachmentName)"
                attachment.lifetime = .keepAlways
                add(attachment)
                return
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        if let lastScreenshot {
            let attachment = XCTAttachment(screenshot: lastScreenshot)
            attachment.name = "preview-render-check-\(attachmentName)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let diagnostics = tileIdentifiers.map { identifier in
            guard let stats = lastStats[identifier] else {
                return "\(identifier): no pixel sample"
            }
            return "\(identifier): distinctColors=\(stats.distinctColors), " +
                "nonBackgroundPixels=\(stats.nonBackgroundPixels)"
        }.joined(separator: "; ")

        XCTFail(
            "Preview tiles did not expose rendered terminal previews; \(diagnostics)",
            file: file,
            line: line
        )
    }

    private func assertPaneTopology(
        paneCount: Int,
        attachmentName: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let paneSheet = elementWithIdentifier("terminal.panes.sheet")
        XCTAssertTrue(paneSheet.waitForExistence(timeout: 5), file: file, line: line)

        let tiles = panePickerTiles()
        XCTAssertEqual(tiles.count, paneCount, file: file, line: line)
        var selectedPaneCount = 0
        for tile in tiles where tile.isSelected {
            selectedPaneCount += 1
        }
        XCTAssertEqual(
            selectedPaneCount,
            1,
            "Exactly one topology pane must be selected.",
            file: file,
            line: line
        )

        if let attachmentName {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = attachmentName
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func previewTileRenderedPixelStats(
        screenshot: XCUIScreenshot,
        tile: XCUIElement
    ) -> (distinctColors: Int, nonBackgroundPixels: Int)? {
        guard let snapshot = previewTileRenderedPixels(
            screenshot: screenshot,
            tile: tile
        ) else { return nil }
        return pixelStats(snapshot)
    }

    private func previewTileRenderedPixels(
        screenshot: XCUIScreenshot,
        tile: XCUIElement
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let cgImage = screenshot.image.cgImage else { return nil }
        guard app.frame.width > 0, app.frame.height > 0 else { return nil }

        let scaleX = CGFloat(cgImage.width) / app.frame.width
        let scaleY = CGFloat(cgImage.height) / app.frame.height
        let tileFrame = tile.frame
        guard tileFrame.width > 0, tileFrame.height > 0 else { return nil }

        let previewFrame = CGRect(
            x: tileFrame.minX + tileFrame.width * 0.08,
            y: tileFrame.minY + tileFrame.height * 0.08,
            width: tileFrame.width * 0.84,
            height: tileFrame.height * 0.68
        )
        let pixelCrop = CGRect(
            x: previewFrame.minX * scaleX,
            y: previewFrame.minY * scaleY,
            width: previewFrame.width * scaleX,
            height: previewFrame.height * scaleY
        )

        return renderedPixels(cgImage: cgImage, crop: pixelCrop)
    }

    private func quantizedColor(_ pixels: [UInt8], offset: Int) -> UInt32 {
        UInt32(pixels[offset] / 4) << 16 |
            UInt32(pixels[offset + 1] / 4) << 8 |
            UInt32(pixels[offset + 2] / 4)
    }

    private func pixelStats(
        _ snapshot: (pixels: [UInt8], width: Int, height: Int)
    ) -> (distinctColors: Int, nonBackgroundPixels: Int) {
        let pixels = snapshot.pixels

        var colorCounts: [UInt32: Int] = [:]
        colorCounts.reserveCapacity(128)

        var index = 0
        let pixelCount = snapshot.width * snapshot.height
        while index < pixelCount {
            let offset = index * 4
            let red = UInt32(pixels[offset] / 4)
            let green = UInt32(pixels[offset + 1] / 4)
            let blue = UInt32(pixels[offset + 2] / 4)
            let color = red << 16 | green << 8 | blue
            colorCounts[color, default: 0] += 1
            index += 1
        }

        let dominantCount = colorCounts.values.max() ?? pixelCount
        return (
            distinctColors: colorCounts.count,
            nonBackgroundPixels: pixelCount - dominantCount
        )
    }

    /// Mean luminance of a screenshot, from 0 (black) to 1 (white).
    private func averageLuminance(_ screenshot: XCUIScreenshot) -> Double? {
        guard let cgImage = screenshot.image.cgImage,
              let snapshot = renderedPixels(
                  cgImage: cgImage,
                  crop: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
              )
        else {
            return nil
        }
        var total = 0.0
        for offset in stride(from: 0, to: snapshot.pixels.count, by: 4) {
            total += 0.2126 * Double(snapshot.pixels[offset])
                + 0.7152 * Double(snapshot.pixels[offset + 1])
                + 0.0722 * Double(snapshot.pixels[offset + 2])
        }
        return total / Double(snapshot.width * snapshot.height) / 255
    }

    private func renderedPixels(
        cgImage: CGImage,
        crop: CGRect
    ) -> (pixels: [UInt8], width: Int, height: Int)? {
        let imageBounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let boundedCrop = crop.integral.intersection(imageBounds)
        guard !boundedCrop.isNull,
              boundedCrop.width >= 1,
              boundedCrop.height >= 1,
              let cropped = cgImage.cropping(to: boundedCrop)
        else {
            return nil
        }

        let cropWidth = cropped.width
        let cropHeight = cropped.height
        var pixels = [UInt8](repeating: 0, count: cropWidth * cropHeight * 4)
        guard let context = CGContext(
            data: &pixels,
            width: cropWidth,
            height: cropHeight,
            bitsPerComponent: 8,
            bytesPerRow: cropWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.draw(
            cropped,
            in: CGRect(x: 0, y: 0, width: cropWidth, height: cropHeight)
        )
        return (pixels: pixels, width: cropWidth, height: cropHeight)
    }

    private func openConnectionSetup() {
        XCTAssertTrue(app.buttons["library.empty.add-server"].waitForExistence(timeout: 5))
        app.buttons["library.empty.add-server"].tap()
        XCTAssertTrue(app.textFields["connection.name"].waitForExistence(timeout: 2))
    }

    private func fillConnectionForm() {
        app.textFields["connection.name"].tap()
        app.textFields["connection.name"].typeText("Example Server")

        app.textFields["connection.host"].tap()
        app.textFields["connection.host"].typeText("127.0.0.1")

        tapFormField(app.textFields["connection.username"])
        typeTextThenReturn("demo", into: app.textFields["connection.username"])

        let password = app.secureTextFields["connection.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 2))
        password.typeText("demo-password")

        XCTAssertTrue(app.buttons["connection.save"].waitForExistence(timeout: 2))
    }

    private func fillTailscaleConnectionForm() {
        app.textFields["connection.name"].tap()
        app.textFields["connection.name"].typeText("Tailscale Server")

        app.textFields["connection.host"].tap()
        app.textFields["connection.host"].typeText("100.64.0.10")

        tapFormField(app.textFields["connection.username"])
        typeTextThenReturn("demo", into: app.textFields["connection.username"])
    }

    /// Taps a server form field once a tap can reach it. A field scrolled out of
    /// view is scrolled back by the tap itself, which then arrives while the form
    /// is still moving and only stops the scroll, so the form is scrolled toward
    /// the field first and the field left to settle.
    private func tapFormField(_ field: XCUIElement) {
        if !field.isHittable {
            if field.frame.maxY < app.frame.midY {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(waitForElementToSettle(field), "\(field) kept moving.")
        field.tap()
    }

    private func waitForElementToSettle(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var previousFrame = element.frame
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let frame = element.frame
            if frame == previousFrame, element.isHittable {
                return true
            }
            previousFrame = frame
        }
        return false
    }

    /// Types the text, waits until the field shows it, then presses Return.
    /// Typed as one burst, the Return can reach the server form before the
    /// field has applied the text: the field then reverts to an earlier value
    /// or ignores the Return, leaving focus on it.
    private func typeTextThenReturn(_ text: String, into field: XCUIElement) {
        typeTextAndConfirm(text, into: field)
        field.typeText("\n")
    }

    private func typeTextAndConfirm(_ text: String, into field: XCUIElement) {
        field.typeText(text)
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", text),
            object: field
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [applied], timeout: 5),
            .completed,
            "\(field) does not show \"\(text)\"."
        )
    }

    /// Taps a sign-in method's segment once the form has settled. A Return in the form's last field scrolls it to
    /// the password field, slowly on a loaded Mac; a snapshot taken while it moves can come back with every frame
    /// infinite, and asking such an element whether it's hittable fails the test outright. So the segment is
    /// asked only once its frame is real, and the form is swiped only if it settles with the segment out of reach.
    private func selectAuthentication(_ name: String) {
        let button = app.buttons[name]
        let reachable = NSPredicate { _, _ in
            guard button.exists else { return false }
            let frame = button.frame
            return !frame.isNull && !frame.isInfinite && !frame.isEmpty && button.isHittable
        }
        func waitUntilReachable() -> Bool {
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reachable, object: nil)], timeout: 8) == .completed
        }
        if !waitUntilReachable() {
            app.swipeUp()
            guard waitUntilReachable() else {
                return XCTFail("Authentication option \(name) is not hittable.")
            }
        }
        button.tap()
    }

    private func fillPublicKeyInstallationServerFields() {
        let host = app.textFields["connection.host"]
        host.tap()
        host.typeText("127.0.0.1")

        let port = app.textFields["connection.port"]
        XCTAssertEqual(port.value as? String, "22")

        let username = app.textFields["connection.username"]
        tapFormField(username)
        typeTextThenReturn("demo", into: username)
    }

    private func saveConnectionAndWaitForTerminal() {
        app.buttons["connection.save"].tap()
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 10))
    }

    private func saveServerAndStartSession() {
        app.buttons["connection.save"].tap()

        let serverDetail = app.descendants(matching: .any)["library.server.detail"]
        XCTAssertTrue(serverDetail.waitForExistence(timeout: 5))
        let newSessionButton = app.buttons["library.server.new-session.empty"]
        XCTAssertTrue(newSessionButton.waitForExistence(timeout: 2))
        newSessionButton.tap()

        let sessionName = app.textFields["connection.session"]
        XCTAssertTrue(sessionName.waitForExistence(timeout: 2))
        sessionName.tap()
        typeTextAndConfirm("base", into: sessionName)
        saveConnectionAndWaitForTerminal()
    }

    /// iOS shows its Save Password offer a second or more after the form
    /// closes, and several seconds later on a freshly booted simulator, so
    /// watch for it for a while.
    private func assertNoPasswordSaveOffer(after action: String) {
        XCTAssertFalse(
            app.buttons["Not Now"].waitForExistence(timeout: 10),
            "iOS offered to save the server password after \(action)."
        )
    }

    private func openHomeFromTerminal() {
        goHomeThroughMenu()

        XCTAssertTrue(app.descendants(matching: .any)["library.list"].waitForExistence(timeout: 5))
    }

    private func openSessionSwitcherFromTerminal() {
        let buttons = app.buttons.matching(identifier: "terminal.sessions")
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5))
        guard let button = uniqueHittableElement(
            in: buttons,
            description: "terminal.sessions"
        ) else {
            XCTFail("Missing hittable terminal Sessions button.")
            return
        }
        button.tap()
    }

    private func disconnectActiveSessionFromSwitcher(named sessionName: String) -> XCUIElement {
        let activeRow = app.descendants(matching: .any)
            .matching(identifier: "terminal.sessions.active-session")
            .matching(NSPredicate(format: "label CONTAINS[c] %@", sessionName))
            .firstMatch
        XCTAssertTrue(activeRow.waitForExistence(timeout: 5))
        activeRow.swipeLeft()

        let disconnectButton = app.buttons["terminal.sessions.disconnect"]
        XCTAssertTrue(disconnectButton.waitForExistence(timeout: 5))
        disconnectButton.tap()

        let recentRow = app.descendants(matching: .any)
            .matching(identifier: "terminal.sessions.recent-session")
            .matching(NSPredicate(format: "label CONTAINS[c] %@", sessionName))
            .firstMatch
        let deadline = Date().addingTimeInterval(5)
        while !recentRow.isHittable, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(
            recentRow.isHittable,
            "Disconnecting from VoiceMux should retain the session under Recent."
        )
        return recentRow
    }

    private func waitForTerminalHomeButton(timeout: TimeInterval = 2) -> XCUIElement {
        if let button = terminalHomeButton(timeout: timeout, allowMissing: false) {
            return button
        }
        XCTFail("Missing terminal navigation button.")
        return app.buttons["terminal.navigation"].firstMatch
    }

    private func optionalTerminalHomeButton(timeout: TimeInterval = 2) -> XCUIElement? {
        terminalHomeButton(timeout: timeout, allowMissing: true)
    }

    private func terminalHomeButton(
        timeout: TimeInterval,
        allowMissing: Bool
    ) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        let identifiedButtons = app.buttons.matching(identifier: "terminal.navigation")
        let labeledButtons = app.buttons.matching(NSPredicate(format: "label == %@", "Navigate"))
        var firstExisting: XCUIElement?

        while Date() < deadline {
            if let button = uniqueHittableElement(in: identifiedButtons, description: "terminal.navigation") {
                return button
            }

            if let button = uniqueHittableElement(in: labeledButtons, description: "Home") {
                return button
            }

            firstExisting = firstExisting ?? firstExistingElement(in: identifiedButtons)
            firstExisting = firstExisting ?? firstExistingElement(in: labeledButtons)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        if let firstExisting, !allowMissing {
            return firstExisting
        }

        if !allowMissing {
            XCTFail("Missing terminal navigation button.")
        }
        return nil
    }

    private func uniqueHittableElement(
        in query: XCUIElementQuery,
        description: String
    ) -> XCUIElement? {
        let elements = hittableElements(in: query)
        if elements.count > 1 {
            XCTFail("Expected at most one hittable \(description) button, found \(elements.count).")
        }
        return elements.first
    }

    private func hittableElements(in query: XCUIElementQuery) -> [XCUIElement] {
        var elements: [XCUIElement] = []
        for index in 0..<query.count {
            let element = query.element(boundBy: index)
            if element.exists && element.isHittable {
                elements.append(element)
            }
        }

        return elements
    }

    private func tapTerminalHomeButton(_ button: XCUIElement) {
        if button.isHittable {
            button.tap()
        } else {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func firstExistingElement(in query: XCUIElementQuery) -> XCUIElement? {
        let element = query.firstMatch
        return element.exists ? element : nil
    }

    private func openNewSessionFromLibrary() {
        let detailButton = app.buttons["library.server.new-session.toolbar"]
        if detailButton.waitForExistence(timeout: 1) {
            detailButton.tap()
            return
        }

        openFirstServerDetail()

        let serverButton = app.buttons["library.server.new-session.toolbar"]
        XCTAssertTrue(serverButton.waitForExistence(timeout: 2))
        if serverButton.isHittable {
            serverButton.tap()
        } else {
            serverButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func installSystemPromptMonitor() {
        addUIInterruptionMonitor(withDescription: "Dismiss optional system prompt") { alert in
            let notNow = alert.buttons["Not Now"]
            if notNow.exists {
                notNow.tap()
                return true
            }

            let cancel = alert.buttons["Cancel"]
            if cancel.exists {
                cancel.tap()
                return true
            }

            let allowPaste = alert.buttons["Allow Paste"]
            if allowPaste.exists {
                allowPaste.tap()
                return true
            }

            return false
        }
    }

    private func openFirstSavedSession() {
        let savedSession = app.descendants(matching: .any)
            .matching(identifier: "library.session.resume")
            .firstMatch
        if savedSession.waitForExistence(timeout: 2) {
            savedSession.tap()
            return
        }

        openFirstServerDetail()

        let serverSession = app.descendants(matching: .any)
            .matching(identifier: "library.session.resume")
            .firstMatch
        XCTAssertTrue(serverSession.waitForExistence(timeout: 3))
        serverSession.tap()
    }

    private func openWindowsSheet() {
        if panePickerIsOpen {
            dismissTopSheetIfPresent()
        }

        if !windowPickerIsOpen {
            let windows = app.buttons["terminal.windows"]
            XCTAssertTrue(windows.waitForExistence(timeout: 10))
            windows.tap()
        }

        XCTAssertTrue(
            waitForAnyPickerElement(
                [
                    elementWithIdentifier("terminal.windows.sheet"),
                    app.buttons["terminal.window.new"],
                    app.buttons["New Window"],
                ],
                timeout: 8
            ),
            "Window picker should present."
        )
    }

    private func openPanesSheet() {
        if windowPickerIsOpen {
            dismissTopSheetIfPresent()
        }

        if !panePickerIsOpen {
            let panes = app.buttons["terminal.panes"]
            XCTAssertTrue(panes.waitForExistence(timeout: 10))
            panes.tap()
        }

        XCTAssertTrue(
            waitForAnyPickerElement(
                [
                    elementWithIdentifier("terminal.panes.sheet"),
                    app.buttons["terminal.pane.split.right"],
                    app.buttons["Split right"],
                ],
                timeout: 8
            ),
            "Pane picker should present."
        )
    }

    private var windowPickerIsOpen: Bool {
        elementWithIdentifier("terminal.windows.sheet").exists
            || app.buttons["terminal.window.new"].exists
            || app.buttons["New Window"].exists
    }

    private var panePickerIsOpen: Bool {
        elementWithIdentifier("terminal.panes.sheet").exists
            || app.buttons["terminal.pane.split.right"].exists
            || app.buttons["Split right"].exists
    }

    private func tapPickerButton(identifier: String, fallbackLabel: String) {
        let identified = app.buttons.matching(identifier: identifier).firstMatch
        let labeled = app.buttons.matching(NSPredicate(format: "label == %@", fallbackLabel)).firstMatch
        guard let button = firstExistingPickerElement([identified, labeled], timeout: 5) else {
            XCTFail("Missing picker button \(identifier) / \(fallbackLabel)")
            return
        }
        button.tap()
    }

    private func waitForHittablePickerButton(
        identifier: String,
        fallbackLabel: String,
        timeout: TimeInterval
    ) -> XCUIElement? {
        let identified = app.buttons.matching(identifier: identifier).firstMatch
        let labeled = app.buttons.matching(NSPredicate(format: "label == %@", fallbackLabel)).firstMatch
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            for button in [identified, labeled] where button.exists && button.isHittable {
                return button
            }

            scrollOpenPickerUp()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }

        return [identified, labeled].first { $0.exists && $0.isHittable }
    }

    private func scrollOpenPickerUp() {
        if swipeFirstHittablePickerTile(identifierPrefix: "terminal.window.tile.") {
            return
        }

        if swipeFirstHittablePickerTile(identifierPrefix: "terminal.pane.tile.") {
            return
        }

        if elementWithIdentifier("terminal.windows.scroll").exists {
            elementWithIdentifier("terminal.windows.scroll").swipeUp(velocity: .slow)
            return
        }

        if elementWithIdentifier("terminal.windows.sheet").exists {
            elementWithIdentifier("terminal.windows.sheet").swipeUp(velocity: .slow)
            return
        }

        if elementWithIdentifier("terminal.panes.sheet").exists {
            elementWithIdentifier("terminal.panes.sheet").swipeUp(velocity: .slow)
            return
        }

        app.swipeUp(velocity: .slow)
    }

    private func swipeFirstHittablePickerTile(identifierPrefix: String) -> Bool {
        let predicate = NSPredicate(format: "identifier BEGINSWITH %@", identifierPrefix)
        for tile in app.buttons.matching(predicate).allElementsBoundByIndex where tile.exists && tile.isHittable {
            tile.swipeUp(velocity: .slow)
            return true
        }

        return false
    }

    private func waitForAnyPickerElement(
        _ elements: [XCUIElement],
        timeout: TimeInterval
    ) -> Bool {
        firstExistingPickerElement(elements, timeout: timeout) != nil
    }

    private func firstExistingPickerElement(
        _ elements: [XCUIElement],
        timeout: TimeInterval
    ) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for element in elements where element.exists {
                return element
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        return elements.first { $0.exists }
    }

    private func elementWithIdentifier(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func panePickerTiles() -> [XCUIElement] {
        app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "terminal.pane.tile."))
            .allElementsBoundByIndex
    }

    private func waitForPanePickerTileCount(
        _ expectedCount: Int,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if panePickerTiles().count == expectedCount {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return panePickerTiles().count == expectedCount
    }

    private func removePanePickerItem(_ tile: XCUIElement) {
        let tilePrefix = "terminal.pane.tile."
        XCTAssertTrue(tile.identifier.hasPrefix(tilePrefix))
        let paneIdentifier = String(tile.identifier.dropFirst(tilePrefix.count))
        XCTAssertFalse(paneIdentifier.isEmpty)

        tile.press(forDuration: 1.0)
        XCTAssertFalse(app.buttons["Rename"].exists, "tmux panes offer Close only.")
        attachScreenshot(named: "tmux-pane-close-menu")
        tapPickerButton(
            identifier: "terminal.pane.remove.\(paneIdentifier)",
            fallbackLabel: "Close"
        )
        tapPickerButton(identifier: "terminal.pane.remove.confirm", fallbackLabel: "Close Pane")
    }

    private func removePickerItem(
        tileIdentifier: String,
        actionIdentifier: String,
        actionLabel: String,
        confirmIdentifier: String,
        confirmLabel: String
    ) {
        let tile = app.buttons[tileIdentifier]
        XCTAssertTrue(tile.waitForExistence(timeout: 5), "Missing picker tile \(tileIdentifier)")
        tile.press(forDuration: 1.0)
        XCTAssertFalse(app.buttons["Rename"].exists, "tmux windows offer Close only.")
        attachScreenshot(named: "tmux-window-close-menu")
        tapPickerButton(identifier: actionIdentifier, fallbackLabel: actionLabel)
        tapPickerButton(identifier: confirmIdentifier, fallbackLabel: confirmLabel)
    }

    /// Types a command and Return. The live server's shell can be the developer's own, so the command starts with a
    /// space, which a shell that ignores such commands keeps out of its history: otherwise every test command lands
    /// there and comes back as a suggestion while later tests type. A test that recalls a command with the arrow keys
    /// keeps it in history, as a left-out command would leave the arrows to recall one of the developer's.
    private func sendTerminalCommand(_ command: String, keepingInHistory: Bool = false) {
        waitForLiveTerminalInputReady(timeout: 10)

        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        }

        app.typeText("\(keepingInHistory ? "" : " ")\(command)\n")
    }

    /// Goes to the current window's pane at `index` (in the menu's order) through the navigation menu.
    @MainActor
    func goToPane(at index: Int, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu", file: file, line: line)
        window.tap()
        let panes = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND identifier ENDSWITH '.connect'"
        ))
        let pane = panes.element(boundBy: index)
        XCTAssertTrue(pane.waitForExistence(timeout: 3), "no pane \(index) in the menu", file: file, line: line)
        pane.tap()
        XCTAssertTrue(
            app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 3),
            "the menu stayed open", file: file, line: line
        )
    }

    /// A simulated pane with 2,000 lines of history, scrolled up so the scroll to bottom button shows.
    @MainActor
    private func launchScrolledUpSimulatedPane() throws -> (terminal: XCUIElement, button: XCUIElement) {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "2000"
        launchSeededSimulatorTerminal()
        hideKeyboardIfPresent()
        let terminal = app.otherElements["terminal.screen"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        terminal.swipeDown(velocity: .slow)
        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "scrolling up did not show the button")
        return (terminal, button)
    }

    /// Swipes the pane up until it shows its history, as `terminal.scroll.position` counts it (rows above the bottom
    /// over 0), and returns the position then. tmux's screen is taller than the one shown, so a swipe or two goes
    /// through the pane's own rows before any history; at most five swipes.
    @MainActor
    private func swipeIntoHistory(_ terminal: XCUIElement, position: XCUIElement) throws -> String {
        var value = ""
        for _ in 0..<5 {
            terminal.swipeDown(velocity: .slow)
            XCTAssertTrue(position.waitForExistence(timeout: 5))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            value = try XCTUnwrap(position.value as? String)
            if (value.split(separator: "/").first.flatMap { Int($0) } ?? 0) > 0 { break }
        }
        return value
    }

    func hideKeyboardIfPresent() {
        guard app.keyboards.firstMatch.exists else { return }

        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        keyboard.tap()
        _ = waitForKeyboardPresence(false, label: "selection copy hide", timeout: 5)
    }

    func waitForSoftwareKeyboardOnScreen(timeout: TimeInterval) -> Bool {
        let keyboard = app.keyboards.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isSoftwareKeyboardOnScreen(keyboard) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        return isSoftwareKeyboardOnScreen(keyboard)
    }

    private func isSoftwareKeyboardOnScreen(_ keyboard: XCUIElement) -> Bool {
        guard keyboard.exists else { return false }
        let frame = keyboard.frame
        return frame.height > 100 && frame.intersects(app.frame)
    }

    private func waitForCopyMenuItem(timeout: TimeInterval) -> XCUIElement {
        waitForSelectionMenuItem("Copy", timeout: timeout)
    }

    private func waitForSelectionMenuItem(
        _ title: String,
        timeout: TimeInterval
    ) -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        let menuItem = app.menuItems[title].firstMatch
        let button = app.buttons[title].firstMatch
        let labeledElement = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", title))
            .firstMatch

        repeat {
            for element in [menuItem, button, labeledElement] where element.exists {
                return element
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline

        XCTFail("Terminal selection should expose the \(title) menu item.")
        return menuItem
    }

    /// Pastes into the empty composer through the app's own Paste action and
    /// returns the draft. The test runner can't check a copy by reading the
    /// pasteboard: iOS denies its read of an item VoiceMux wrote (PBErrorDomain
    /// 13) without offering an Allow Paste prompt.
    private func pasteIntoEmptyComposer(timeout: TimeInterval = 5) -> String? {
        let field = app.textViews["terminal.composer.field"]
        if !field.exists {
            let composerToggle = app.buttons["terminal.composer.toggle"]
            XCTAssertTrue(composerToggle.waitForExistence(timeout: 10))
            composerToggle.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        field.press(forDuration: 0.8)
        waitForSelectionMenuItem("Paste", timeout: timeout).tap()

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, ((field.value as? String) ?? "").isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return field.value as? String
    }

    private func clearAndCloseComposer() {
        let field = app.textViews["terminal.composer.field"]
        if let draft = field.value as? String, !draft.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        }
        closeComposer()
    }

    private func backgroundAndReactivateApp(backgroundDuration: TimeInterval) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            waitForAppState(
                [.runningBackground, .runningBackgroundSuspended],
                timeout: 10
            ),
            "App should leave the foreground after pressing Home."
        )

        RunLoop.current.run(until: Date().addingTimeInterval(backgroundDuration))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
    }

    private func waitForAppState(
        _ states: [XCUIApplication.State],
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if states.contains(app.state) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return states.contains(app.state)
    }

    private func waitForElementToDisappear(
        _ element: XCUIElement,
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return !element.exists
    }

    private func openFirstServerDetail() {
        let server = app.descendants(matching: .any)
            .matching(identifier: "library.server.row")
            .firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        if !server.isHittable {
            app.swipeUp()
            XCTAssertTrue(server.waitForExistence(timeout: 2))
        }

        server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
    }

    private var activeSessionRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "library.active-session.show")
    }

    private func tapFontDefaultToggle() {
        if app.switches["settings.use-default-font"].exists {
            app.switches["settings.use-default-font"].switches.firstMatch.tap()
            return
        }

        app.buttons["settings.use-default-font"].tap()
    }

    private func attach(name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dismissTopSheetIfPresent() {
        for identifier in [
            "terminal.panes.close",
            "terminal.windows.close",
            "terminal.sessions.close",
        ] {
            let closeButton = app.buttons[identifier]
            if closeButton.exists, closeButton.isHittable {
                closeButton.tap()
                return
            }
        }

        let sheet = app.otherElements.matching(identifier: "PopoverDismissRegion").firstMatch
        if sheet.exists, sheet.isHittable {
            sheet.tap()
            return
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()
        sleep(1)
        if optionalTerminalHomeButton(timeout: 0.2) != nil { return }

        app.swipeDown()
    }
}

/// `GhosttyKeyboardBackdropExperiment.defaultsKey`, which the UI tests can't import.
private enum GhosttyKeyboardBackdropExperimentKey {
    static let key = "terminal.keyboard.solidBackdrop"
}
