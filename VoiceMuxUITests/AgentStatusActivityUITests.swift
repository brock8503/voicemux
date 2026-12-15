import XCTest

/// The agent status Live Activity on a simulated server with two agents working and one waiting: it starts once the
/// session's states arrive, then shows on the Home Screen's island, expanded on a long press, and in the
/// Notification Center as the lock screen shows it. The pictures are for people; the test asserts on the log line.
final class AgentStatusActivityUITests: VoiceMuxUITestCase {
    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    @MainActor
    func testIslandFollowsSimulatedAgents() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"agents","panes":[0,1,2,3]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_AGENT_STATES"] = #"{"0":"1","1":"1","2":"2","3":"0"}"#
        // Late enough for the pictures of the live counts; the reconnect drops too, so the stale look holds a while.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "40"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_RECONNECT"] = "1"
        launchSeededSimulatorTerminal()

        let started = NSPredicate(format: "value CONTAINS %@", " agentStatus.started")
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: started, object: probe)], timeout: 15),
            .completed,
            "the Live Activity never started"
        )

        goHome()
        keep("compact")

        // A long press on the island opens the expanded view, which reads the counts.
        island.press(forDuration: 1.2)
        _ = springboard.descendants(matching: .any)[Self.counts].firstMatch.waitForExistence(timeout: 3)
        keep("expanded")
        goHome()

        // The Notification Center shows the activity as the lock screen does.
        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6))
        top.press(forDuration: 0.1, thenDragTo: middle)
        XCTAssertTrue(
            springboard.descendants(matching: .any)[Self.counts].firstMatch.waitForExistence(timeout: 5),
            "the Notification Center doesn't show the counts"
        )
        keep("lock-screen")
        goHome()

        // The counts dim in place once the app is suspended, at the stale date the app set.
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 45)
        keep("later")
    }

    /// With every agent idle the activity still starts, and shows only the orb: on the island, expanded, and in the
    /// Notification Center as the lock screen shows it.
    @MainActor
    func testIslandShowsOnlyTheOrbWhenEveryAgentIsIdle() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"agents","panes":[0,1]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_AGENT_STATES"] = #"{"0":"0","1":"0"}"#
        launchSeededSimulatorTerminal()

        let started = NSPredicate(format: "value CONTAINS %@", " agentStatus.started")
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: started, object: probe)], timeout: 15),
            .completed,
            "the Live Activity never started"
        )

        goHome()
        keep("idle-compact")
        island.press(forDuration: 1.2)
        _ = springboard.descendants(matching: .any)[Self.idle].firstMatch.waitForExistence(timeout: 3)
        keep("idle-expanded")
        goHome()

        let top = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6))
        top.press(forDuration: 0.1, thenDragTo: middle)
        let banner = springboard.descendants(matching: .any)[Self.idleBanner].firstMatch
        let shown = banner.waitForExistence(timeout: 5)
        keep("idle-lock-screen")
        XCTAssertTrue(shown, "the Notification Center doesn't show the idle orb")
        XCTAssertFalse(springboard.descendants(matching: .any)["0 agents working, 0 waiting"].exists)
        goHome()
    }

    /// What VoiceOver reads for the orb alone, and for the lock screen's banner, when every agent is idle.
    private static let idle = "All agents idle"
    private static let idleBanner = "VoiceMux, All agents idle"

    /// The counts as VoiceOver reads them, for two agents working and one waiting.
    private static let counts = "2 agents working, 1 waiting"

    /// Home, then the Home Screen's icons, so the picture isn't of the app sliding away.
    @MainActor private func goHome() {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        _ = springboard.icons.firstMatch.waitForExistence(timeout: 5)
    }

    @MainActor private var island: XCUICoordinate {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03))
    }

    @MainActor private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
