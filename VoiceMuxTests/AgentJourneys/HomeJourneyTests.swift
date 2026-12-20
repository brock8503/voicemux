import XCTest
@testable import VoiceMux

/// Fast twins of the agent UI tests that start from Home (AgentUITests, AgentE2ETests). Asking from Home's bar
/// becomes starting a text conversation and sending the question.
@MainActor
final class HomeJourneyTests: XCTestCase {
    /// A tmux that answers what it's asked, so open_session finishes once it has the window indexes (as J5's UI test
    /// sets up); the seeded session's recorded attach answers nothing after it.
    private static let answeringWindows: [SimulatedTmuxServer.Window] = [.init(id: 0, index: 0, name: "window-0", panes: [0])]

    private func ask(_ journey: AgentJourney, _ text: String) async {
        await journey.launch(presentation: .expanded)
        await journey.model.agent.send(text)
    }

    /// Replaces the retired UI test AgentUITests.testAskBarWorksWithEmptyLibrary: with no servers, the agent lists none
    /// and says so.
    func testAskBarWorksWithEmptyLibrary() async throws {
        let journey = try await makeAgentJourney(script: "list-servers-from-home", seedsServer: false)
        XCTAssertTrue(journey.model.library.servers.isEmpty)
        await ask(journey, "what servers do I have?")
        let done = await journey.waitUntil { journey.toolStatus("t1")?.contains("done") == true }
        XCTAssertTrue(done, "status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertTrue(journey.controlCalls.contains { $0.hasPrefix("servers()") }, "calls: \(journey.controlCalls)")
        XCTAssertTrue(journey.model.agent.transcript.contains { item in
            if case .agent(_, let text, _) = item { text == "You haven't added any servers yet." } else { false }
        })
    }

    /// Replaces the retired UI test AgentUITests.testNoHighlightWhenOpenFails: an open that fails outlines no row and
    /// opens no terminal.
    func testNoHighlightWhenOpenFails() async throws {
        let journey = try await makeAgentJourney(script: "open-session-fails-from-home")
        await ask(journey, "open my ui-test session")
        let failed = await journey.waitUntil { journey.toolStatus("t1")?.contains("failed") == true }
        XCTAssertTrue(failed, "status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertNil(AgentHomeHighlight.runningRecord(in: journey.model.agent.transcript), "a row reads Opening")
        let row = AgentHomeHighlight.make(journey.model.agent.transcript)?
            .row(servers: journey.model.library.servers, sessionTiers: { _ in [["ui-test"]] })
        XCTAssertNil(row, "the row reads Opening")
        XCTAssertEqual(journey.control.screen, .home, "the terminal opened")
    }

    /// Replaces the retired UI test AgentUITests.testOpenSessionNeedingPasswordShowsSetupSheet: when the session's
    /// password is gone, opening it starts the connection setup instead of the terminal. (The drawer docking under the
    /// sheet is the sheet presenter's, so the UI test's.)
    func testOpenSessionNeedingPasswordShowsSetupSheet() async throws {
        let journey = try await makeAgentJourney(
            script: "open-session-from-home", windows: Self.answeringWindows, losesPasswordAfterDiscovery: true
        )
        await journey.launch(presentation: .expanded)
        // Not awaited: open_session waits for the setup the user would finish, so the send doesn't return.
        let asking = Task { await journey.model.agent.send("open my ui-test session") }
        defer { asking.cancel() }
        let setup = await journey.waitUntil(timeout: .seconds(15)) { journey.model.setupSessionID != nil }
        XCTAssertTrue(setup, "the connection setup didn't start; status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertEqual(journey.control.screen, .home, "the terminal opened")
    }

    /// Replaces the retired UI test AgentE2ETests.testJ1OpenSessionFromHomeThenAskAboutIt: asked from Home, the agent
    /// opens the session, the terminal shows it, and the agent is told where the user is.
    func testJ1OpenSessionFromHomeThenAskAboutIt() async throws {
        let journey = try await makeAgentJourney(script: "open-session-from-home", windows: Self.answeringWindows)
        await ask(journey, "open my ui-test session")
        let opened = await journey.waitUntil(timeout: .seconds(15)) {
            if case .terminal = journey.control.screen { true } else { false }
        }
        XCTAssertTrue(opened, "the terminal didn't open; status: \(String(describing: journey.toolStatus("t1")))")
        XCTAssertTrue(journey.controlCalls.contains { $0.hasPrefix("openSession(UI Test Server, ui-test)") }, "calls: \(journey.controlCalls)")
        let told = await journey.waitUntil {
            journey.transport?.contextUpdates.contains { $0.hasPrefix("User switched to session ui-test on UI Test Server") } == true
        }
        XCTAssertTrue(told, "context: \(journey.transport?.contextUpdates ?? [])")
    }
}
