import XCTest
@testable import VoiceMux

final class AgentHomeHighlightTests: XCTestCase {
    private func open(_ id: String, _ summary: String, _ status: AgentToolStatus) -> AgentTranscriptItem {
        .tool(AgentToolRecord(id: id, name: "open_session", summary: summary, status: status))
    }

    /// Replaces the retired UI test AgentUITests.testHomeRowShowsOpeningWhileTheAgentOpensIt.
    func testRunningOpenSessionHighlights() {
        let items = [open("1", "server: \"mac\", session: \"main\"", .running)]
        XCTAssertEqual(AgentHomeHighlight.make(items), AgentHomeHighlight(server: "mac", session: "main"))
    }

    func testLatestRunningWins() {
        let items = [
            open("1", "server: \"a\", session: \"x\"", .running),
            open("2", "server: \"b\", session: \"y\"", .running),
        ]
        XCTAssertEqual(AgentHomeHighlight.make(items), AgentHomeHighlight(server: "b", session: "y"))
    }

    func testDoneOpenSessionDoesNotHighlight() {
        XCTAssertNil(AgentHomeHighlight.make([open("1", "server: \"mac\", session: \"main\"", .done)]))
    }

    func testNoHighlightWhenOpenFails() {
        let summary = "server: \"mac\", session: \"main\""
        for status in [AgentToolStatus.failed("x"), .awaitingApproval, .denied] {
            XCTAssertNil(AgentHomeHighlight.make([open("1", summary, status)]))
        }
    }

    func testOtherToolsAndMalformedSummariesIgnored() {
        let other = AgentTranscriptItem.tool(AgentToolRecord(
            id: "o", name: "read_pane", summary: "server: \"mac\", session: \"main\"", status: .running))
        XCTAssertNil(AgentHomeHighlight.make([other, open("1", "garbage", .running), open("2", "", .running)]))
    }

    func testSummaryFormatMatchesRouter() throws {
        for (server, session) in [("mac", "main"), ("my \"box\", home", "dev, \"two\""), ("héllo", "a b")] {
            let args = try JSONSerialization.data(withJSONObject: ["server": server, "session": session])
            let summary = AgentToolSummary.format(name: "open_session", arguments: args)
            XCTAssertEqual(
                AgentHomeHighlight.make([open("1", summary, .running)]),
                AgentHomeHighlight(server: server, session: session), summary)
        }
    }

    // MARK: Resolving the row as open_session does

    private static let mac = SavedServer(displayName: "Mac", host: "mac.example.test", username: "me")
    private static let lowerMac = SavedServer(displayName: "mac", host: "mac2.example.test", username: "me")
    private static let build = SavedServer(displayName: "Build Box", host: "build.example.test", username: "me")

    private func row(
        _ server: String, _ session: String, servers: [SavedServer], tiers: [[String]] = [["logs"]]
    ) -> AgentHomeHighlight.Row? {
        AgentHomeHighlight(server: server, session: session).row(servers: servers, sessionTiers: { _ in tiers })
    }

    func testRowResolvesAUniqueCaseInsensitiveServerAndSession() {
        XCTAssertEqual(
            row("build box", "LOGS", servers: [Self.mac, Self.build]),
            AgentHomeHighlight.Row(serverID: Self.build.id, session: "logs")
        )
    }

    func testAnExactServerNameWinsOverACaseVariant() {
        XCTAssertEqual(row("Mac", "logs", servers: [Self.lowerMac, Self.mac])?.serverID, Self.mac.id)
        XCTAssertEqual(row("mac", "logs", servers: [Self.mac, Self.lowerMac])?.serverID, Self.lowerMac.id)
    }

    func testTwoCaseVariantsOfTheServerAndNoExactOneIsAmbiguous() {
        XCTAssertNil(row("MAC", "logs", servers: [Self.mac, Self.lowerMac]))
        XCTAssertNil(row("nowhere", "logs", servers: [Self.mac]))
    }

    func testSessionNamesResolveLikewiseInTheToolsOrder() {
        XCTAssertEqual(row("Mac", "Logs", servers: [Self.mac], tiers: [["logs", "Logs"]])?.session, "Logs", "exact wins")
        XCTAssertNil(row("Mac", "LOGS", servers: [Self.mac], tiers: [["logs", "Logs"]]), "two case variants")
        XCTAssertEqual(
            row("Mac", "LOGS", servers: [Self.mac], tiers: [["logs", "Logs"], ["logs"]])?.session, "logs",
            "an ambiguous tier falls through to the next, as the tool's lookups do"
        )
        XCTAssertEqual(
            row("Mac", "api", servers: [Self.mac], tiers: [["logs"], ["API"], ["api"]])?.session, "API",
            "the first tier that has it, as open sessions come before discovered ones"
        )
        XCTAssertNil(row("Mac", "api", servers: [Self.mac], tiers: [["logs"]]))
    }

    func testRowMatchesOnlyItsServerAndExactSession() {
        let row = AgentHomeHighlight.Row(serverID: Self.mac.id, session: "Logs")
        XCTAssertTrue(row.matches(serverID: Self.mac.id, session: "Logs"))
        XCTAssertFalse(row.matches(serverID: Self.mac.id, session: "logs"))
        XCTAssertFalse(row.matches(serverID: Self.lowerMac.id, session: "Logs"))
    }

    func testRunningRecordIsTheLatestRunningOpenSession() {
        let items = [
            open("1", "server: \"a\", session: \"x\"", .running),
            open("2", "server: \"b\", session: \"y\"", .running),
            open("3", "server: \"c\", session: \"z\"", .done),
        ]
        XCTAssertEqual(AgentHomeHighlight.runningRecord(in: items)?.id, "2")
        XCTAssertNil(AgentHomeHighlight.runningRecord(in: [open("1", "server: \"a\", session: \"x\"", .failed("no"))]))
    }
}
