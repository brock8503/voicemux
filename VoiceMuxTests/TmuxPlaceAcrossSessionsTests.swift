import XCTest
@testable import VoiceMux

/// History keeps places across tmux sessions: a place opens again by the session the server still lists when the
/// session is neither open nor saved, and its window's name and number last a relaunch.
@MainActor
final class TmuxPlaceAcrossSessionsTests: XCTestCase {
    private let serverA = UUID()
    private let serverB = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 1000)
    private var defaults: UserDefaults!
    private let suite = "TmuxPlaceAcrossSessionsTests"
    private var clock = Date(timeIntervalSinceReferenceDate: 0)

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func place(_ server: UUID, _ session: String, _ window: String) -> TmuxPlace {
        TmuxPlace(serverID: server, sessionName: session, windowID: window, paneID: "%" + window.dropFirst())
    }

    /// A history at `current` that has been, newest first, at `places`.
    private func history(_ current: TmuxPlace, been places: [TmuxPlace]) -> TmuxPlaceHistory {
        var history = TmuxPlaceHistory()
        var clock = 0.0
        for place in places.reversed() + [current] {
            history.arrive(at: place, now: Date(timeIntervalSinceReferenceDate: clock))
            clock += 2
            history.settle(now: Date(timeIntervalSinceReferenceDate: clock))
        }
        return history
    }

    private func open(_ server: UUID, _ name: String) -> TmuxPlaceSessions.Open {
        TmuxPlaceSessions.Open(id: UUID(), serverID: server, sessionName: name, topology: nil)
    }

    private func available(_ server: UUID, _ name: String) -> TerminalNavigationSession.Route {
        .available(RemoteSessionIdentity(serverID: server, locator: SessionLocator(backend: .tmux, name: name)))
    }

    /// tmux moved the connection from A to C (prefix-s), which renamed A's saved session to C. A still runs on the
    /// server, so its places stay, and open A by the server's list.
    func testPlacesInASessionTmuxSwitchedAwayFromStayAndReopenIt() {
        let firstA = place(serverA, "A", "@1"), secondA = place(serverA, "A", "@2")
        let sessions = TmuxPlaceSessions(
            open: [open(serverA, "C")],
            saved: [SavedWorkspace(serverID: serverA, sessionName: "C")],
            discovered: [serverA: ["A", "C"]]
        )
        let entries = history(place(serverA, "C", "@7"), been: [secondA, firstA])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.tmuxWindowID), ["@2", "@1"])
        XCTAssertEqual(entries.map(\.route), [available(serverA, "A"), available(serverA, "A")])
        XCTAssertEqual(entries.map(\.isConnected), [false, false])
    }

    /// A session that was never saved, closed on this phone but still on the server, keeps its places.
    func testPlacesInAClosedUnsavedSessionTheServerStillListsStay() {
        let sessions = TmuxPlaceSessions(open: [open(serverB, "B")], discovered: [serverA: ["A"]])
        let entries = history(place(serverB, "B", "@1"), been: [place(serverA, "A", "@3")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.route), [available(serverA, "A")])
    }

    /// A session the server no longer lists, and that isn't open or saved, has ended: its places aren't listed.
    func testPlacesInASessionThatEndedAreNotListed() {
        let sessions = TmuxPlaceSessions(open: [open(serverB, "B")], discovered: [serverA: ["other"]])
        let entries = history(place(serverB, "B", "@1"), been: [place(serverA, "A", "@3")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries, [])
    }

    /// A saved session wins over the server's list, so a place reopens the user's own saved session.
    func testASavedSessionWinsOverTheServersList() {
        let saved = SavedWorkspace(serverID: serverA, sessionName: "A")
        let sessions = TmuxPlaceSessions(open: [open(serverB, "B")], saved: [saved], discovered: [serverA: ["A"]])
        let entries = history(place(serverB, "B", "@1"), been: [place(serverA, "A", "@3")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.route), [.recent(saved.id)])
    }

    /// Flip goes to a place whose session only the server's list knows.
    func testFlipGoesToAPlaceTheServerStillLists() {
        let logs = place(serverA, "A", "@3")
        let sessions = TmuxPlaceSessions(open: [open(serverA, "C")], discovered: [serverA: ["A", "C"]])
        XCTAssertEqual(history(place(serverA, "C", "@7"), been: [logs]).flipDestination(in: sessions), logs)
    }

    private func recorder() -> TmuxPlaceRecorder {
        TmuxPlaceRecorder(store: TmuxPlaceHistoryStore(defaults: defaults)) { [unowned self] in clock }
    }

    /// A place on a second server reads by its window's name and number after a relaunch, before its session is
    /// open again.
    func testAKeptPlaceKeepsItsWindowsNameAndNumberAcrossARelaunch() throws {
        let logs = place(serverA, "A", "@3"), editor = place(serverB, "B", "@1")
        let first = recorder()
        first.label([logs.windowKey: .init(name: "logs", index: 4), editor.windowKey: .init(name: "editor", index: 0)])
        first.arrive(at: logs)
        clock += 2
        first.arrive(at: editor)
        clock += 2
        first.settle()

        let relaunched = recorder()
        XCTAssertEqual(relaunched.labels[logs.windowKey], .init(name: "logs", index: 4))
        let sessions = TmuxPlaceSessions(saved: [SavedWorkspace(serverID: serverA, sessionName: "A")])
        let entry = try XCTUnwrap(relaunched.history.navigationEntries(
            in: sessions, labels: relaunched.labels, now: now
        ).first)
        XCTAssertEqual(entry.windowName, "logs")
        XCTAssertEqual(entry.index, 4)
    }

    /// Only kept places' labels are saved: a window seen but never stayed at leaves no name behind.
    func testALabelOfAWindowNeverKeptIsNotSaved() {
        let logs = place(serverA, "A", "@3"), seen = place(serverA, "A", "@9")
        let first = recorder()
        first.label([logs.windowKey: .init(name: "logs", index: 4), seen.windowKey: .init(name: "secret", index: 9)])
        first.arrive(at: logs)
        clock += 2
        first.settle()
        XCTAssertNil(recorder().labels[seen.windowKey])
        XCTAssertEqual(recorder().labels[logs.windowKey], .init(name: "logs", index: 4))
    }

    /// A place forgotten takes its label with it.
    func testForgettingAPlaceForgetsItsSavedLabel() {
        let logs = place(serverA, "A", "@3")
        let first = recorder()
        first.label([logs.windowKey: .init(name: "logs", index: 4)])
        first.arrive(at: logs)
        clock += 2
        first.settle()
        first.forget { $0.serverID == self.serverA }
        XCTAssertNil(recorder().labels[logs.windowKey])
    }
}
