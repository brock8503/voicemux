import XCTest
@testable import VoiceMux

final class VoiceMuxToolSchemaExportTests: XCTestCase {
    /// Where a rewrite goes: the source tree this file was built from.
    private static let fixturesDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    /// A fixture as built into the test bundle. Read from there, not from `#filePath`: the train builds on one Mac
    /// and runs the tests on another, where that path is a different checkout, maybe at an older commit.
    private func fixture(_ name: String) throws -> Data {
        let bundled = Bundle(for: Self.self).url(forResource: name, withExtension: nil)
        let url = try XCTUnwrap(bundled, "\(name) not bundled")
        return try Data(contentsOf: url)
    }

    private func entries(fullControl: Bool) throws -> [[String: Any]] {
        let data = try VoiceMuxToolSchemaExport.elevenLabsClientTools(fullControl: fullControl)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func assertMatchesFixture(_ name: String, fullControl: Bool) throws {
        let url = Self.fixturesDirectory.appendingPathComponent(name)
        let data = try VoiceMuxToolSchemaExport.elevenLabsClientTools(fullControl: fullControl)
        if ProcessInfo.processInfo.environment["VOICEMUX_UPDATE_AGENT_TOOL_SNAPSHOT"] == "1" {
            try data.write(to: url, options: .atomic)
            throw XCTSkip("Rewrote \(url.path)")
        }
        let expected = try fixture(name)
        XCTAssertEqual(
            String(decoding: data, as: UTF8.self),
            String(decoding: expected, as: UTF8.self),
            "Tool schema changed. Re-run with VOICEMUX_UPDATE_AGENT_TOOL_SNAPSHOT=1 and sync the agent."
        )
    }

    func testExportMatchesSnapshot() throws {
        try assertMatchesFixture("agent-tools.snapshot.json", fullControl: false)
    }

    /// Used by `sync_agent_tools.py --full-control`.
    func testFullControlExportMatchesSnapshot() throws {
        try assertMatchesFixture("agent-tools.full-control.snapshot.json", fullControl: true)
    }

    func testFullControlExportHasTmuxTool() throws {
        let list = try entries(fullControl: true)
        XCTAssertEqual(list.count, 25)
        XCTAssertTrue(list.contains { $0["name"] as? String == "tmux" })
        XCTAssertEqual(try entries(fullControl: false).count, 24)
    }

    func testEntryShapeAndTimeouts() throws {
        let tiers = Dictionary(uniqueKeysWithValues: VoiceMuxToolCatalog.all(fullControl: true).map { ($0.name, $0.tier) })
        for entry in try entries(fullControl: true) {
            let name = try XCTUnwrap(entry["name"] as? String)
            XCTAssertEqual(entry["type"] as? String, "client")
            XCTAssertEqual(entry["expects_response"] as? Bool, true)
            XCTAssertFalse((entry["description"] as? String ?? "").isEmpty)
            let long = name == "run_command" || name == "open_session" || tiers[name] == .act || tiers[name] == .destructive
            XCTAssertEqual(entry["response_timeout_secs"] as? Int, long ? 120 : 20, name)
            let params = try XCTUnwrap(entry["parameters"] as? [String: Any])
            XCTAssertEqual(params["type"] as? String, "object")
            if let required = params["required"] as? [Any] { XCTAssertFalse(required.isEmpty, name) }
        }
    }

    /// `sync_agent_tools.py` reads this list to know which agent tools it owns.
    func testNamesFixtureMatchesCatalog() throws {
        let names = try JSONDecoder().decode([String].self, from: fixture("agent-tools.names.json"))
        XCTAssertEqual(names, names.sorted())
        XCTAssertEqual(Set(names), Set(VoiceMuxToolCatalog.all(fullControl: true).map(\.name)))
        XCTAssertEqual(names.count, 25)
    }

    func testRunCommandHasLongTimeout() throws {
        let run = try XCTUnwrap(entries(fullControl: false).first { $0["name"] as? String == "run_command" })
        XCTAssertEqual(run["response_timeout_secs"] as? Int, 120)
        let list = try XCTUnwrap(entries(fullControl: false).first { $0["name"] as? String == "list_servers" })
        XCTAssertEqual(list["response_timeout_secs"] as? Int, 20)
    }
}
