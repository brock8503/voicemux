import XCTest
@testable import VoiceMux

final class AcknowledgementsTests: XCTestCase {
    func testTheBundledListCarriesTheRequiredNotices() throws {
        let items = Acknowledgement.bundled()
        let names = Set(items.map(\.name))

        XCTAssertGreaterThan(items.count, 40)
        for required in ["Remux", "Ghostty", "JetBrains Mono", "Citadel", "swift-nio-ssh", "tmux logo"] {
            XCTAssertTrue(names.contains(where: { $0.localizedCaseInsensitiveContains(required) }), "missing \(required)")
        }
        let voicemux = try XCTUnwrap(items.first { $0.name == "Remux" })
        XCTAssertTrue(voicemux.text.contains("Copyright (c) 2026 h3nock"))
        XCTAssertTrue(items.allSatisfy { !$0.text.isEmpty })
        XCTAssertFalse(items.contains { $0.license.contains("GPL") }, "no GPL-family code ships")
    }
}
