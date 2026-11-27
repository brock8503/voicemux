import XCTest

/// The UI test sources, bundled into the unit tests as a folder resource so they can be checked here.
enum AgentUITestSources {
    struct Source {
        var path: String
        var text: String
    }

    /// Every Swift file under the bundled `VoiceMuxUITests` folder, with its path inside that folder.
    static func all() throws -> [Source] {
        guard let root = Bundle(for: AgentUITestHygieneTests.self).url(forResource: "VoiceMuxUITests", withExtension: nil) else {
            return []
        }
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var sources: [Source] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            sources.append(Source(path: path, text: try String(contentsOf: url, encoding: .utf8)))
        }
        return sources.sorted { $0.path < $1.path }
    }
}

/// Keeps the agent UI tests waiting on the UI rather than on the clock.
final class AgentUITestHygieneTests: XCTestCase {
    /// The agent UI tests and their shared support.
    private func agentSources() throws -> [AgentUITestSources.Source] {
        try AgentUITestSources.all().filter { source in
            let name = (source.path as NSString).lastPathComponent
            return name.hasPrefix("Agent") || source.path.hasPrefix("Support/")
        }
    }

    func testNoSleepInAgentUITests() throws {
        let sources = try agentSources()
        XCTAssertTrue(sources.contains { $0.path == "AgentUITests.swift" }, "AgentUITests.swift is missing from the bundled sources")
        let sleep = try NSRegularExpression(pattern: #"\bu?sleep\(|Thread\.sleep|Task\.sleep"#)
        for source in sources {
            for (index, line) in source.text.components(separatedBy: "\n").enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                let range = NSRange(code.startIndex..., in: code)
                if sleep.firstMatch(in: code, range: range) != nil {
                    XCTFail("VoiceMuxUITests/\(source.path):\(index + 1) sleeps; wait for the UI with waitForExistence or waitForLabel instead: \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
    }
}
