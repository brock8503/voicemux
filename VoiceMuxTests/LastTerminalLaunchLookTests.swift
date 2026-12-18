import XCTest
@testable import VoiceMux

/// Q9 (user, 2026-12-18): a launch that reopens the last terminal shows the terminal's own "Opening session" from its
/// first frame, on the terminal's background, instead of "Loading VoiceMux". The launch reads the kept terminal and
/// its theme before the library loads, without using it up.
final class LastTerminalLaunchLookTests: XCTestCase {
    private let suite = "LastTerminalLaunchLookTests"
    private var defaults: UserDefaults!
    private let server = UUID()

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testPeekingLeavesTheKeptTerminalForTheReopen() {
        let store = LastTerminalStore(defaults: defaults)
        let kept = LastTerminal(SavedWorkspace(serverID: server, sessionName: "work"), theme: .dracula)
        store.remember(kept)
        XCTAssertEqual(store.peek(), kept)
        XCTAssertEqual(store.take(), kept)
        XCTAssertNil(store.peek())
    }

    func testTheThemeIsKeptWithTheTerminal() {
        let store = LastTerminalStore(defaults: defaults)
        store.remember(LastTerminal(SavedWorkspace(serverID: server, sessionName: "work"), theme: .voicemuxLight))
        XCTAssertEqual(store.peek()?.theme, .voicemuxLight)
    }

    func testOneKeptBeforeThemesWereKeptStillReadsWithoutATheme() throws {
        let workspace = SavedWorkspace(serverID: server, sessionName: "work")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(LastTerminal(workspace))) as? [String: Any]
        )
        object["theme"] = nil
        defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: LastTerminalStore.key)
        let read = try XCTUnwrap(LastTerminalStore(defaults: defaults).peek())
        XCTAssertNil(read.theme)
        XCTAssertTrue(read.matches(workspace))
    }

    func testTheLaunchLooksLikeTheTerminalOnlyWhenOneIsKept() {
        XCTAssertEqual(LaunchLook(kept: nil), .loading)
        let kept = LastTerminal(SavedWorkspace(serverID: server, sessionName: "work"), theme: .voicemuxLight)
        XCTAssertEqual(LaunchLook(kept: kept), .openingSession(.voicemuxLight))
        XCTAssertEqual(LaunchLook(kept: LastTerminal(SavedWorkspace(serverID: server, sessionName: "work"))),
                       .openingSession(TerminalSettings.default.theme))
    }
}
