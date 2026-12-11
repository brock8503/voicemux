import XCTest

/// Screenshots of the setup wizard's screens, for the user to see beside the mocks. Skipped unless
/// `TEST_RUNNER_VOICEMUX_SETUP_SCREENSHOTS` names a directory; each screen is written there as
/// `<screen>-<theme>-<portrait|landscape>.png`, in Dracula and Latte. Latte is the tmux plugin's theme and needs a
/// session to carry it; a screen shown before any session uses VoiceMux Light instead. Each step lane adds its own.
final class SetupScreenshotTests: VoiceMuxUITestCase {
    enum Theme: String {
        case dracula
        /// The tmux plugin's Latte, through the session's tmux options.
        case latte
        /// For screens with no session to carry Latte.
        case voicemuxLight
    }

    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard let path = ProcessInfo.processInfo.environment["VOICEMUX_SETUP_SCREENSHOTS"], !path.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_VOICEMUX_SETUP_SCREENSHOTS to a directory to take these.")
        }
        directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }

    func testWelcome() throws {
        try captureBeforeAnySession("welcome", environment: ["VOICEMUX_UI_TEST_SETUP": "firstLaunch"]) {
            self.waitFor("setup.page.welcome")
        }
    }

    func testPlaceholderStep() throws {
        try captureBeforeAnySession("step-placeholder", environment: ["VOICEMUX_UI_TEST_SETUP_START": "server"]) {
            self.waitFor("setup.page.server.placeholder")
        }
    }

    func testDoneWithSkippedSteps() throws {
        let environment = [
            "VOICEMUX_UI_TEST_SETUP_START": "tmuxPlugin",
            "VOICEMUX_UI_TEST_SETUP_OUTCOMES": "server=skipped,voice=skipped,tour=skipped,appearance=done",
        ]
        try captureBeforeAnySession("done-skipped", environment: environment) {
            self.waitFor("setup.page.tmuxPlugin.install")
            self.app.buttons["setup.skip"].tap()
            self.waitFor("setup.page.done")
        }
    }

    func testFocusedHeaderInDracula() throws {
        try capture("focused-header", theme: .dracula, environment: ["VOICEMUX_UI_TEST_SETUP_FOCUSED": "voice"]) {
            self.waitFor("setup.page.voice.agent")
        }
    }

    /// Settings over a terminal, so Latte comes from the session's tmux options: its top, with Run setup again and
    /// the Server row, and further down, the tmux and voice rows.
    func testSettingsRows() throws {
        for theme in [Theme.dracula, .latte] {
            try capture("settings-top", theme: theme, environment: [:], seeded: true) {
                self.openSettingsOverTheTerminal()
            }
            try capture("settings-tmux-voice", theme: theme, environment: [:], seeded: true) {
                self.openSettingsOverTheTerminal()
                let voice = self.app.descendants(matching: .any)["settings.setup.voice"].firstMatch
                self.scrollToSetUpVoice(voice)
            }
        }
    }

    /// A focused wizard from Settings over a terminal, in Latte: opened in portrait, where the row takes a tap,
    /// then turned.
    func testFocusedHeaderInLatte() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal()
        openSettingsOverTheTerminal()
        let voice = app.descendants(matching: .any)["settings.setup.voice"].firstMatch
        scrollToSetUpVoice(voice)
        voice.tap()
        waitFor("setup.page.voice.agent")
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            _ = app.descendants(matching: .any)["setup.never"].waitForExistence(timeout: 1)
            let file = directory.appendingPathComponent("focused-header-latte-\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
        }
    }

    // MARK: Voice

    private static let voiceAgentID = "agent_01jxshot4k2f"

    private func voiceEnvironment(_ extra: [String: String]) -> [String: String] {
        ["VOICEMUX_UI_TEST_AGENT_STORE": "memory"].merging(extra) { $1 }
    }

    /// Leaves for the home screen and comes back, as from ElevenLabs, so the clipboard fake fills the ID.
    private func leaveAndReturn() {
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 5)
        app.activate()
        _ = app.wait(for: .runningForeground, timeout: 5)
    }

    func testVoiceChecklist() throws {
        try captureBeforeAnySession("voice-checklist", environment: voiceEnvironment([
            "VOICEMUX_UI_TEST_SETUP_START": "voice",
        ])) {
            self.waitFor("setup.page.voice.checklist")
        }
    }

    /// All five rows checked: the ID from the clipboard, the tools synced and the agent heard.
    func testVoiceChecklistDone() throws {
        let environment = voiceEnvironment([
            "VOICEMUX_UI_TEST_SETUP_START": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": Self.voiceAgentID,
            "VOICEMUX_UI_TEST_SETUP_VOICE_SYNC": "ok", "VOICEMUX_UI_TEST_SETUP_VOICE_CALL": "ok",
        ])
        try captureBeforeAnySession("voice-checklist-done", environment: environment) {
            self.waitFor("setup.page.voice.checklist")
            self.leaveAndReturn()
            self.typeVoiceKey()
            self.tapVoice("setup.voice.sync")
            self.tapVoice("setup.voice.applySync")
            self.waitFor("setup.voice.syncResult")
            self.tapVoice("setup.voice.call")
            XCTAssertTrue(self.app.descendants(matching: .any)["setup.voice.callStatus"].firstMatch
                .waitForLabel(containing: "Heard", timeout: 5))
            self.tapVoice("setup.voice.hangUp")
            self.voicePage.swipeDown()
        }
    }

    /// The plan before Apply.
    func testVoiceSyncPlan() throws {
        let environment = voiceEnvironment([
            "VOICEMUX_UI_TEST_SETUP_START": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": Self.voiceAgentID,
            "VOICEMUX_UI_TEST_SETUP_VOICE_SYNC": "ok",
        ])
        try captureBeforeAnySession("voice-sync-plan", environment: environment) {
            self.waitFor("setup.page.voice.checklist")
            self.leaveAndReturn()
            self.typeVoiceKey()
            self.tapVoice("setup.voice.sync")
            self.waitFor("setup.voice.applySync")
            self.voicePage.swipeUp(velocity: .slow)
        }
    }

    func testVoiceSyncFailed() throws {
        let environment = voiceEnvironment([
            "VOICEMUX_UI_TEST_SETUP_START": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": Self.voiceAgentID,
            "VOICEMUX_UI_TEST_SETUP_VOICE_SYNC": "failed",
        ])
        try captureBeforeAnySession("voice-sync-failed", environment: environment) {
            self.waitFor("setup.page.voice.checklist")
            self.leaveAndReturn()
            self.typeVoiceKey()
            self.tapVoice("setup.voice.sync")
            self.waitFor("setup.voice.syncResult")
        }
    }

    func testVoiceFocusedPages() throws {
        let environment = voiceEnvironment([
            "VOICEMUX_UI_TEST_SETUP_FOCUSED": "voice", "VOICEMUX_UI_TEST_SETUP_VOICE_CLIPBOARD": Self.voiceAgentID,
        ])
        try captureBeforeAnySession("voice-focused-1", environment: environment) {
            self.waitFor("setup.page.voice.agent")
        }
        try captureBeforeAnySession("voice-focused-2-found", environment: environment) {
            self.waitFor("setup.page.voice.agent")
            self.app.buttons["setup.primary"].tap()
            self.waitFor("setup.page.voice.agentID")
            self.leaveAndReturn()
            self.revealVoiceIDNote()
        }
        try captureBeforeAnySession("voice-focused-3", environment: environment) {
            self.showFocusedVoiceToolsPage()
        }
    }

    private func showFocusedVoiceToolsPage() {
        waitFor("setup.page.voice.agent")
        app.buttons["setup.primary"].tap()
        waitFor("setup.page.voice.agentID")
        leaveAndReturn()
        revealVoiceIDNote()
        app.buttons["setup.primary"].tap()
        waitFor("setup.page.voice.tools")
    }

    private func typeVoiceKey() {
        let field = app.secureTextFields["setup.voice.apiKey"]
        revealVoice(field)
        field.tap()
        field.typeText("sk_shot_key")
        dropVoiceKeyboard()
    }

    private func dropVoiceKeyboard() {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let returnKey = keyboard.buttons.matching(NSPredicate(format: "label IN {'Return', 'return', 'Done', 'done'}"))
            .firstMatch
        if returnKey.exists { returnKey.tap() } else { app.typeText("\n") }
        _ = keyboard.waitForNonExistence(timeout: 2)
    }

    private func tapVoice(_ identifier: String) {
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(identifier)")
        revealVoice(button)
        button.tap()
    }

    /// The Voice step's page: a Form, scrolled by its collection view, as the other Form pages' shots are.
    private var voicePage: XCUIElement { app.collectionViews.firstMatch }

    /// The note under the Agent ID that it is one. The page is a Form, which makes a row only once it scrolls into
    /// view, and in landscape the field starts below it.
    private func revealVoiceIDNote() {
        let found = app.descendants(matching: .any)["setup.voice.agentID.note"].firstMatch
        revealVoice(found)
        XCTAssertTrue(found.waitForExistence(timeout: 5), "no setup.voice.agentID.note")
    }

    private func revealVoice(_ target: XCUIElement) {
        dropVoiceKeyboard()
        let page = voicePage
        // The page scrolls under the pinned buttons, where a tap would land on Continue.
        let buttonsTop = app.buttons["setup.primary"].frame.minY - 12
        // A drag between the bar and the buttons: a swipe on the Form doesn't scroll it in landscape, where little
        // of the page shows between them.
        let barBottom = app.navigationBars.firstMatch.frame.maxY
        let frame = page.frame
        let origin = page.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: frame.width / 2, dy: buttonsTop - 16 - frame.minY))
        let end = origin.withOffset(CGVector(dx: frame.width / 2, dy: barBottom + 16 - frame.minY))
        for _ in 0..<30 where !(target.exists && target.isHittable && target.frame.maxY <= buttonsTop) {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    /// The tmux plugin step on the seeded server, from Home before any session, so the light theme is VoiceMux
    /// Light: each fake answer, the confirmation, the result, and the focused wizard's three pages.
    func testTmuxPluginStep() throws {
        func environment(_ outcome: String, focused: Bool = false) -> [String: String] {
            var environment = Self.seededServerEnvironment
            environment[focused ? "VOICEMUX_UI_TEST_SETUP_FOCUSED" : "VOICEMUX_UI_TEST_SETUP_START"] =
                focused ? "tmux" : "tmuxPlugin"
            environment["VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN"] = outcome
            return environment
        }
        try captureBeforeAnySession("tmux-tpm", environment: environment("tpm")) {
            self.waitFor("setup.tmuxPlugin.change")
        }
        try captureBeforeAnySession("tmux-no-tpm", environment: environment("noTpm")) {
            self.waitFor("setup.tmuxPlugin.change")
        }
        try captureBeforeAnySession("tmux-installed", environment: environment("installed")) {
            self.waitFor("setup.tmuxPlugin.status")
            self.waitForPrimary("Continue")
        }
        try captureBeforeAnySession("tmux-confirm", environment: environment("tpm")) {
            self.openTmuxPluginConfirmation()
        }
        try captureBeforeAnySession("tmux-result", environment: environment("tpm")) {
            self.openTmuxPluginConfirmation().tap()
            self.waitFor("setup.tmuxPlugin.result")
        }
        try captureBeforeAnySession("tmux-failed", environment: environment("failed")) {
            self.openTmuxPluginConfirmation().tap()
            self.waitFor("setup.tmuxPlugin.failure")
        }
        try captureBeforeAnySession(
            "tmux-no-server", environment: ["VOICEMUX_UI_TEST_SETUP_START": "tmuxPlugin"]
        ) {
            self.waitFor("setup.page.tmuxPlugin.install")
        }
        try captureBeforeAnySession("tmux-focused-check", environment: environment("tpm", focused: true)) {
            self.waitFor("setup.tmuxPlugin.status")
            self.waitForPrimary("Next")
        }
        try captureBeforeAnySession("tmux-focused-change", environment: environment("tpm", focused: true)) {
            self.waitForPrimary("Next")
            self.app.buttons["setup.primary"].tap()
            self.waitFor("setup.tmuxPlugin.change")
        }
        try captureBeforeAnySession("tmux-focused-result", environment: environment("tpm", focused: true)) {
            self.waitForPrimary("Next")
            self.app.buttons["setup.primary"].tap()
            self.openTmuxPluginConfirmation().tap()
            self.waitForPrimary("Next")
            self.app.buttons["setup.primary"].tap()
            self.waitFor("setup.page.tmuxPlugin.result")
        }
    }

    /// Install plugin, once the check has answered; returns the confirmation's Back Up and Install.
    @discardableResult
    private func openTmuxPluginConfirmation() -> XCUIElement {
        waitForPrimary("Install plugin")
        app.buttons["setup.primary"].tap()
        let confirm = app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "setup.tmuxPlugin.confirm", "Back Up and Install")
        ).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "no confirmation")
        return confirm
    }

    // MARK: Tour, Make it yours, Terminal, Keyboard & Toolbar

    private func swipePageUp(times: Int = 1) {
        let page = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
        for _ in 0..<times {
            page.swipeUp(velocity: .slow)
        }
    }

    func testTour() throws {
        let environment = ["VOICEMUX_UI_TEST_SETUP_START": "tour"]
        try captureBeforeAnySession("tour-composer", environment: environment) {
            self.waitFor("setup.page.tour.cards")
        }
        try captureBeforeAnySession("tour-agent-dots", environment: environment) {
            self.waitFor("setup.page.tour.cards")
            let pager = self.app.descendants(matching: .any)["setup.tour.pager"].firstMatch
            // In landscape before features' sideways card, the pager is under the fold and not in the tree.
            guard pager.waitForExistence(timeout: 2) else { return }
            for shown in 2...5 {
                guard pager.exists, pager.isHittable else { return }
                pager.swipeLeft()
                _ = pager.waitForValue("\(shown) of 5", timeout: 3)
            }
        }
    }

    func testMakeItYours() throws {
        let environment = ["VOICEMUX_UI_TEST_SETUP_START": "appearance"]
        try captureBeforeAnySession("look", environment: environment) {
            self.waitFor("setup.page.appearance.look")
        }
        try captureBeforeAnySession("look-bottom", environment: environment) {
            self.waitFor("setup.page.appearance.look")
            self.swipePageUp(times: 3)
        }
        try capture("look-latte-chosen", theme: .dracula, environment: environment) {
            self.waitFor("setup.page.appearance.look")
            let latte = self.app.descendants(matching: .any)["settings.theme"].firstMatch.buttons["Latte"]
            for _ in 0..<10 where !(latte.exists && latte.isHittable) {
                self.swipePageUp()
            }
            latte.tap()
            self.swipePageUp(times: 2)
            self.app.collectionViews.firstMatch.swipeDown(velocity: .slow)
        }
    }

    func testMakeItYoursAtTheLargestText() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        defer { app.launchArguments.removeAll() }
        let environment = ["VOICEMUX_UI_TEST_SETUP_START": "appearance"]
        try capture("look-largest-text", theme: .dracula, environment: environment) {
            self.waitFor("setup.page.appearance.look")
            self.swipePageUp(times: 2)
        }
        try capture("look-largest-text-bottom", theme: .dracula, environment: environment) {
            self.waitFor("setup.page.appearance.look")
            self.swipePageUp(times: 6)
        }
    }

    /// The header at the largest text: the full wizard's "Setup · 4 of 6" and a focused wizard's long step name.
    func testHeaderAtTheLargestText() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        defer { app.launchArguments.removeAll() }
        try capture("header-largest-text", theme: .dracula, environment: ["VOICEMUX_UI_TEST_SETUP_START": "appearance"]) {
            self.waitFor("setup.page.appearance.look")
        }
        try capture("header-focused-largest-text", theme: .dracula, environment: ["VOICEMUX_UI_TEST_SETUP_FOCUSED": "keyboard"]) {
            self.waitFor("setup.page.keyboard.keys")
        }
    }

    /// Walks a focused wizard's pages, writing each.
    private func captureFocusedPages(_ focus: String, _ screens: [(name: String, page: String)]) throws {
        for (index, screen) in screens.enumerated() {
            try captureBeforeAnySession(screen.name, environment: ["VOICEMUX_UI_TEST_SETUP_FOCUSED": focus]) {
                self.waitFor(screens[0].page)
                // Each tap waits for the page it brings, or a tap during the slide is lost.
                for earlier in screens.prefix(index + 1).dropFirst() {
                    self.app.buttons["setup.primary"].tap()
                    self.waitFor(earlier.page)
                }
            }
        }
    }

    func testTerminalWizard() throws {
        try captureFocusedPages("terminal", [
            ("terminal-theme", "setup.page.terminal.theme"),
            ("terminal-text", "setup.page.terminal.text"),
            ("terminal-screen", "setup.page.terminal.screen"),
        ])
    }

    func testKeyboardWizard() throws {
        try captureFocusedPages("keyboard", [
            ("keyboard-keys", "setup.page.keyboard.keys"),
            ("keyboard-composer", "setup.page.keyboard.composer"),
            ("keyboard-menus", "setup.page.keyboard.menus"),
        ])
    }

    private func waitForPrimary(_ label: String) {
        let primary = app.buttons["setup.primary"]
        let deadline = Date().addingTimeInterval(5)
        while primary.label != label, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(primary.label, label)
    }

    /// Swipes in the form's middle: in landscape, `scrollSettings`' drag at the leading edge lands in the inset, and
    /// frames don't say where the screen's edges are, so this stops at the first swipe that shows the row, and
    /// swipes back if one went past it.
    private func scrollToSetUpVoice(_ voice: XCUIElement) {
        for _ in 0..<40 where !(voice.exists && voice.isHittable) {
            settingsForm.swipeUp(velocity: .slow)
        }
        for _ in 0..<40 where !(voice.exists && voice.isHittable) {
            settingsForm.swipeDown(velocity: .slow)
        }
        XCTAssertTrue(voice.exists && voice.isHittable, "no Set up voice row")
    }

    private func openSettingsOverTheTerminal() {
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5))
    }

    // Step 1, Connect a server.

    func testServerStep() throws {
        try captureBeforeAnySession("server-connect", environment: ["VOICEMUX_UI_TEST_SETUP_START": "server"]) {
            self.waitFor("setup.page.server.connect")
        }
        try captureBeforeAnySession("server-checked", environment: ["VOICEMUX_UI_TEST_SETUP_START": "server"]) {
            self.connectTheServerStep()
        }
        let missing = ["VOICEMUX_UI_TEST_SETUP_START": "server", "VOICEMUX_UI_TEST_TMUX_MISSING": "1"]
        try captureBeforeAnySession("server-tmux-missing", environment: missing) {
            self.connectTheServerStep()
        }
    }

    /// The focused Server wizard's three pages, from Settings over a session: opened in portrait, then turned.
    func testFocusedServerPages() throws {
        for theme in [Theme.dracula, .latte] {
            app.terminate()
            app.launchEnvironment = [:]
            switch theme {
            case .latte: app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
            default: app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme.rawValue
            }
            XCUIDevice.shared.orientation = .portrait
            launchSeededSimulatorTerminal()
            openSettingsOverTheTerminal()
            let row = app.descendants(matching: .any)["settings.setup.server"].firstMatch
            scrollToSetUpVoice(row)
            row.tap()
            waitFor("setup.page.server.where")
            typeServer()
            try shootBothWays("server-where-\(theme.rawValue)")
            app.buttons["setup.primary"].tap()
            waitFor("setup.page.server.key")
            try shootBothWays("server-key-\(theme.rawValue)")
            app.buttons["setup.primary"].tap()
            waitFor("setup.page.server.check")
            app.buttons["setup.primary"].tap()
            waitFor("setup.server.check.connected")
            try shootBothWays("server-check-\(theme.rawValue)")
        }
    }

    private func typeServer() {
        for (identifier, text) in [("setup.server.host", "mac-mini.local"), ("setup.server.user", "kyle")] {
            let field = app.textFields[identifier]
            XCTAssertTrue(field.waitForExistence(timeout: 5), "no \(identifier)")
            field.tap()
            field.typeText(text)
        }
    }

    private func connectTheServerStep() {
        waitFor("setup.page.server.connect")
        typeServer()
        app.buttons["setup.primary"].tap()
        waitFor("setup.server.check.tmux")
    }

    /// The screen as it is, in portrait and then landscape, named `<name>-<orientation>.png`, back in portrait after.
    private func shootBothWays(_ name: String) throws {
        for (orientation, label) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            _ = app.descendants(matching: .any)["setup.never"].waitForExistence(timeout: 1)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("\(name)-\(label).png"))
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// A screen shown before any session: Dracula and VoiceMux Light, each in portrait and landscape.
    func captureBeforeAnySession(
        _ screen: String, environment: [String: String], show: @escaping () -> Void
    ) throws {
        for theme in [Theme.dracula, .voicemuxLight] {
            try capture(screen, theme: theme, environment: environment, show: show)
        }
    }

    /// Launches with `environment` in `theme`, brings the screen up with `show`, and writes it in both orientations.
    func capture(
        _ screen: String, theme: Theme, environment: [String: String], seeded: Bool = false,
        show: @escaping () -> Void
    ) throws {
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            app.terminate()
            XCUIDevice.shared.orientation = orientation
            app.launchEnvironment = environment
            switch theme {
            case .dracula, .voicemuxLight:
                app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme.rawValue
            case .latte:
                app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
            }
            if seeded {
                launchSeededSimulatorTerminal()
            } else {
                launchSimulatorApp()
            }
            show()
            // Let the wizard's cover finish sliding in.
            _ = app.descendants(matching: .any)["setup.never"].waitForExistence(timeout: 1)
            let file = directory.appendingPathComponent("\(screen)-\(theme.rawValue)-\(name).png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: file)
        }
    }

    func waitFor(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            app.descendants(matching: .any)[identifier].firstMatch.waitForExistence(timeout: 10),
            "no \(identifier)", file: file, line: line
        )
    }
}
