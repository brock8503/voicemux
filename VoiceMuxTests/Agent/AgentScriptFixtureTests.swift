import XCTest
@testable import VoiceMux

/// Checks the bundled agent scripts in `VoiceMuxApp/Resources/AgentScripts`, the only scripts UI tests replay.
@MainActor
final class AgentScriptFixtureTests: XCTestCase {
    /// The fixtures plan 12's library promises; later journeys launch with them.
    private static let plannedFixtures = [
        "live-on-start", "echo", "read-pane-on-start", "read-pane-then-answer", "new-window-run-command",
        "run-command-needs-approval", "close-window-approval", "voice-captions", "open-session-from-home",
        "transport-drop", "mcp-approval", "activity-highlight",
    ]

    /// The host MCP server's tools (plan 11), the only names an `mcpApproval` may carry.
    private static let hostTools: Set<String> = [
        "host_list_sessions", "host_capture_pane", "host_send_keys", "host_run", "host_new_window",
    ]

    private static var appBundle: Bundle { Bundle(for: AgentSession.self) }

    private func fixtureURLs() throws -> [URL] {
        let urls = Self.appBundle.urls(forResourcesWithExtension: "json", subdirectory: "AgentScripts") ?? []
        XCTAssertFalse(urls.isEmpty, "no fixtures in the app bundle's AgentScripts folder")
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func fixtures() throws -> [(name: String, script: AgentScript)] {
        try fixtureURLs().map { url in
            (url.deletingPathExtension().lastPathComponent, try JSONDecoder().decode(AgentScript.self, from: Data(contentsOf: url)))
        }
    }

    func testAllFixturesDecode() throws {
        for url in try fixtureURLs() {
            XCTAssertNoThrow(
                try JSONDecoder().decode(AgentScript.self, from: Data(contentsOf: url)),
                "\(url.lastPathComponent) does not decode"
            )
        }
    }

    func testPlannedFixturesExist() {
        for name in Self.plannedFixtures {
            XCTAssertNoThrow(try AgentScript.load(named: name, bundle: Self.appBundle), "missing fixture \(name)")
        }
    }

    func testFixtureToolNamesExistInCatalog() throws {
        let catalog = Set(VoiceMuxToolCatalog.all(fullControl: true).map(\.name))
        for (name, script) in try fixtures() {
            for step in script.steps {
                for case .toolCall(let id, let tool, _) in step.emit {
                    XCTAssertTrue(catalog.contains(tool), "\(name).json call \(id) names \(tool), which VoiceMuxToolCatalog lacks")
                }
            }
        }
    }

    func testFixtureMCPApprovalsNameHostTools() throws {
        for (name, script) in try fixtures() {
            for step in script.steps {
                for case .mcpApproval(let id, let tool, _) in step.emit {
                    XCTAssertTrue(tool.hasPrefix("host_"), "\(name).json approval \(id) names \(tool), not a host_ tool")
                    XCTAssertTrue(Self.hostTools.contains(tool), "\(name).json approval \(id) names \(tool), not a plan 11 host tool")
                }
            }
        }
    }

    func testEveryFixtureReferencedByUITestsExists() throws {
        let sources = try AgentUITestSources.all()
        XCTAssertFalse(sources.isEmpty, "the UI test sources are missing from the unit test bundle")
        // The script name is the first argument; a comment may sit between the parenthesis and it.
        let pattern = try NSRegularExpression(pattern: #"launchWithAgentScript\(\s*(?://[^\n]*\n\s*)*"([^"]+)""#)
        var referenced: Set<String> = []
        for source in sources {
            let range = NSRange(source.text.startIndex..., in: source.text)
            for match in pattern.matches(in: source.text, range: range) {
                guard let nameRange = Range(match.range(at: 1), in: source.text) else { continue }
                referenced.insert(String(source.text[nameRange]))
            }
        }
        XCTAssertFalse(referenced.isEmpty, "found no launchWithAgentScript calls in the UI test sources")
        for name in referenced.sorted() {
            XCTAssertNoThrow(try AgentScript.load(named: name, bundle: Self.appBundle), "UI tests launch with \(name), which has no fixture")
        }
    }
}
