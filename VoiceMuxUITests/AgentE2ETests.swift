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

    // MARK: - Helpers
}
