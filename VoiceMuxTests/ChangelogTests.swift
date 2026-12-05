import XCTest
@testable import VoiceMux

/// The changelog tools/generate-changelog writes, as the app reads and shows it.
final class ChangelogTests: XCTestCase {
    private let json = """
    {"version": 1, "builds": [
     {"build": "486900", "date": "2026-12-05T18:00:00+00:00", "commit": "abc", "notes": ["Say why a server failed", "Add What's New"]},
     {"build": "486794", "date": "2026-12-04T20:31:07-08:00", "commit": "def", "notes": []}
    ]}
    """

    func testItReadsTheGeneratorsJSONNewestFirst() throws {
        let log = try XCTUnwrap(Changelog.decoded(Data(json.utf8)))
        XCTAssertEqual(log.builds.map(\.build), ["486900", "486794"])
        XCTAssertEqual(log.builds[0].notes, ["Say why a server failed", "Add What's New"])
        XCTAssertEqual(log.builds[1].notes, [])
    }

    func testEachBuildHasADay() throws {
        let log = try XCTUnwrap(Changelog.decoded(Data(json.utf8)))
        XCTAssertNotNil(log.builds[0].day)
        XCTAssertNotNil(log.builds[1].day)
        let undated = Changelog.Build(build: "1", date: "yesterday", notes: [])
        XCTAssertNil(undated.day)
    }

    func testAnUnreadableChangelogIsNoneAndLogged() {
        let store = VoiceMuxLogger.shared.store
        store.clear()
        XCTAssertNil(Changelog.decoded(Data("{\"builds\": 3}".utf8)))
        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains("changelog.unreadable"), log)
    }

    /// A build the TestFlight job didn't make has no changelog in its bundle.
    func testABundleWithoutTheGeneratedFileHasNone() {
        XCTAssertNil(Changelog.bundled(Bundle(for: Self.self)))
    }
}
