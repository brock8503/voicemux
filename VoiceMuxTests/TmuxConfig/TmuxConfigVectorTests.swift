import XCTest
@testable import VoiceMux

/// Runs the cases shared with the tmux plugin (`tests/vectors.json`). Each
/// task adds the option names it parses to `supportedOptionPrefixes`.
final class TmuxConfigVectorTests: XCTestCase {
    static let supportedOptionPrefixes = [
        "@voicemux-theme", "@voicemux-font", "@voicemux-font-size",
        "@voicemux-predict-typing", "@voicemux-zoom-multipane",
        "@voicemux-haptics-bells", "@voicemux-haptics-keys", "@voicemux-starter-shortcuts",
        "@voicemux-app-format", "@voicemux-schema",
        "@voicemux-alias-", "@voicemux-menu-", "@voicemux-toolbar-", "@voicemux-composer-", "@voicemux-collection-",
        "@voicemux-words", "@voicemux-words-file",
    ]

    private struct Vectors: Decodable {
        struct Case: Decodable {
            struct Problem: Decodable {
                let option: String
                let code: String
            }

            let id: String
            let options: [String: String]
            let problems: [Problem]
        }

        let cases: [Case]
    }

    /// A prefix names an option exactly, or a family when it ends in a dash.
    private func isSupported(_ option: String) -> Bool {
        Self.supportedOptionPrefixes.contains { $0.hasSuffix("-") ? option.hasPrefix($0) : option == $0 }
    }

    func testSharedVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tmux-config-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        var ran = 0
        for vector in vectors.cases where vector.options.keys.allSatisfy(isSupported) {
            ran += 1
            let config = TmuxVoiceMuxConfig.parse(vector.options)
            let actual = Set(config.problems.map { "\($0.option) \($0.code.rawValue)" })
            let expected = Set(vector.problems.map { "\($0.option) \($0.code)" })
            XCTAssertEqual(actual, expected, vector.id)
        }
        XCTAssertGreaterThan(ran, 0)
    }
}
