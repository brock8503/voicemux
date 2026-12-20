import XCTest

/// Scripted end-to-end journeys. Each crosses several features and checks both what the user sees and what
/// the app did: the app-control calls (`recordedControlCalls()`) and the transport's calls (`transportLog()`).
/// The agent replays bundled scripts and the server is simulated, so nothing reaches ElevenLabs or SSH.
final class AgentE2ETests: AgentUITestCase {
    /// For a screen to come up: a terminal opening, the drawer or voice screen coming and going.
    private let navigation: TimeInterval = 8
    /// For what changes inside the drawer or dock once it is up.
    private let inDrawer: TimeInterval = 3

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private var dock: XCUIElement { app.buttons["agent.dock"] }
    private var drawer: XCUIElement { element("agent.drawer") }

    // MARK: J8

    func testJ8BackgroundEndsTextConversation() {
        launchWithAgentScript("live-on-start")
        startAgentDocked()
        XCTAssertTrue(dock.waitToExist(timeout: navigation))
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: inDrawer), "transport log: \(transportLog())")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: navigation) || app.wait(for: .runningBackgroundSuspended, timeout: 1))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: navigation))

        // Ended in the background, and hidden at once, so no end line flashes on return.
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: navigation), "transport log: \(transportLog())")
        XCTAssertTrue(element("agent.dock.placeholder").waitForExistence(timeout: navigation), "the bar came back with the ended conversation")
        XCTAssertFalse(element("agent.launch.live-dot").exists, "the launch button still shows a live conversation")

        startAgentDocked()
        XCTAssertTrue(dock.waitToExist(timeout: navigation))
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: inDrawer))
        XCTAssertEqual(transportLog().filter { !$0.hasPrefix("context:") }, ["start(text)"], "no new conversation")
    }

    // MARK: J9

    func testJ9DraculaThemeAgentUI() {
        launchWithAgentScript("echo", opensTerminal: false)
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: navigation))
        settings.tap()
        // The theme sits below Settings' setup rows and Font, off screen, where the form hasn't made it yet.
        XCTAssertTrue(settingsForm.waitToExist(timeout: navigation))
        let dracula = app.buttons["Dracula"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(dracula) }, "no Dracula theme in Settings")
        dracula.tap()
        XCTAssertTrue(app.staticTexts["Dracula"].firstMatch.waitToExist(timeout: inDrawer))
        app.navigationBars.buttons.firstMatch.tap()

        let session = element("library.session.resume")
        XCTAssertTrue(session.waitToExist(timeout: navigation))
        session.tap()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: navigation))
        openAgentDrawer()
        triggerScriptedText("hello")
        XCTAssertTrue(agentBubbles.firstMatch.waitForLabel(containing: "echo: hello", timeout: inDrawer))
        XCTAssertTrue(drawer.exists)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "agent-drawer-dracula"
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: - Helpers

    private var agentBubbles: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "agent.bubble.script-agent"))
    }
}
