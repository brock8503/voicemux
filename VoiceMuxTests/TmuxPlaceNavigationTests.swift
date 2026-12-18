import XCTest
@testable import VoiceMux

/// What History lists of the places kept, how each opens, and where Flip goes.
final class TmuxPlaceNavigationTests: XCTestCase {
    private let server = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 1000)

    static func pane(_ id: TmuxPaneID, in window: TmuxWindowID) -> TmuxSessionController.PaneInfo {
        TmuxSessionController.PaneInfo(
            id: id, windowID: window, x: 0, y: 0, width: 80, height: 24, columns: 80, rows: 24,
            currentCommand: "", currentPath: "", phase: .live
        )
    }

    static func window(_ id: TmuxWindowID, _ name: String, active: TmuxPaneID?) -> TmuxSessionController.WindowInfo {
        TmuxSessionController.WindowInfo(
            id: id, name: name, active: false, zoomed: false, width: 80, height: 24, activePaneID: active
        )
    }

    /// Session "main": window @1 "logs" (panes %1, %2), window @2 "build" (pane %3), on @2.
    static func topology() -> TmuxSessionController.TopologySnapshot {
        TmuxSessionController.TopologySnapshot(
            sessionName: "main",
            windows: [window(1, "logs", active: 2), window(2, "build", active: 3)],
            panes: [pane(1, in: 1), pane(2, in: 1), pane(3, in: 2)],
            activeWindowID: 2
        )
    }

    private func place(_ session: String, _ window: String, _ pane: String) -> TmuxPlace {
        TmuxPlace(serverID: server, sessionName: session, windowID: window, paneID: pane)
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

    private func openMain(id: UUID = UUID()) -> TmuxPlaceSessions.Open {
        TmuxPlaceSessions.Open(
            id: id, serverID: server, sessionName: "main", topology: Self.topology(),
            paneIndexes: [1: TmuxPaneIndex(window: 4, pane: 0), 3: TmuxPaneIndex(window: 7, pane: 0)],
            agentStates: [2: .working]
        )
    }

    func testAPlaceInAnOpenSessionTakesItsWindowsLiveNameNumberAndAgents() throws {
        let openID = UUID()
        let sessions = TmuxPlaceSessions(open: [openMain(id: openID)])
        let entries = history(place("main", "@2", "%3"), been: [place("main", "@1", "%2")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        let logs = try XCTUnwrap(entries.first { $0.tmuxWindowID == "@1" })
        XCTAssertEqual(logs.windowName, "logs")
        XCTAssertEqual(logs.index, 4)
        XCTAssertEqual(logs.agentStates, [.working])
        XCTAssertEqual(logs.lastPaneID, "%2")
        XCTAssertEqual(logs.route, .active(openID))
        XCTAssertTrue(logs.isConnected)
        XCTAssertEqual(logs.id, "\(server)|main|@1")
    }

    func testThePlaceOnScreenIsNotListed() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        let entries = history(place("main", "@2", "%3"), been: [place("main", "@1", "%2")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.tmuxWindowID), ["@1"])
    }

    func testAFirstVisitListsNothing() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        XCTAssertEqual(history(place("main", "@2", "%3"), been: []).navigationEntries(
            in: sessions, labels: [:], now: now
        ), [])
    }

    func testWhileAnArrivalIsPendingThePlaceLeftComesFirstNewestFirst() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        var history = history(place("main", "@2", "%3"), been: [place("main", "@1", "%1")])
        history.arrive(at: place("main", "@1", "%2"), now: Date(timeIntervalSinceReferenceDate: 100))
        let entries = history.navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.tmuxWindowID), ["@2", "@1"])
        XCTAssertGreaterThan(entries[0].lastSeen, entries[1].lastSeen)
    }

    func testAGonePaneOpensItsWindowsActivePane() throws {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        let entries = history(place("main", "@2", "%3"), been: [place("main", "@1", "%9")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertNil(try XCTUnwrap(entries.first { $0.tmuxWindowID == "@1" }).lastPaneID)
    }

    func testAGoneWindowIsLeftOut() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        let entries = history(place("main", "@2", "%3"), been: [place("main", "@8", "%8"), place("main", "@1", "%1")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.tmuxWindowID), ["@1"])
    }

    func testAPlaceInASavedSessionReconnectsAndUsesItsLastSeenLabel() throws {
        let saved = SavedWorkspace(serverID: server, sessionName: "api")
        let sessions = TmuxPlaceSessions(open: [openMain()], saved: [saved])
        let away = place("api", "@5", "%6")
        let labels = [away.windowKey: TmuxPlaceRecorder.Label(name: "server", index: 2)]
        let entries = history(place("main", "@2", "%3"), been: [away])
            .navigationEntries(in: sessions, labels: labels, now: now)
        let entry = try XCTUnwrap(entries.first { $0.sessionName == "api" })
        XCTAssertEqual(entry.route, .recent(saved.id))
        XCTAssertFalse(entry.isConnected)
        XCTAssertEqual(entry.windowName, "server")
        XCTAssertEqual(entry.index, 2)
        XCTAssertEqual(entry.lastPaneID, "%6")
    }

    func testAPlaceWithNoLabelIsCalledWindow() throws {
        let saved = SavedWorkspace(serverID: server, sessionName: "api")
        let sessions = TmuxPlaceSessions(open: [openMain()], saved: [saved])
        let entries = history(place("main", "@2", "%3"), been: [place("api", "@5", "%6")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        let entry = try XCTUnwrap(entries.first { $0.sessionName == "api" })
        XCTAssertEqual(entry.windowName, "Window")
        XCTAssertNil(entry.index)
    }

    func testAPlaceWhoseSessionIsNeitherOpenNorSavedIsLeftOut() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        let entries = history(place("main", "@2", "%3"), been: [place("ended", "@1", "%1")])
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries, [])
    }

    func testFlipGoesToThePlaceLeft() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        let left = place("main", "@1", "%2")
        XCTAssertEqual(history(place("main", "@2", "%3"), been: [left]).flipDestination(in: sessions), left)
    }

    func testFlipSkipsAPlaceWhoseSessionEnded() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        let older = place("main", "@1", "%2")
        let history = history(place("main", "@2", "%3"), been: [place("ended", "@1", "%1"), older])
        XCTAssertEqual(history.flipDestination(in: sessions), older)
    }

    func testFlipHasNowhereToGoWithNothingLeft() {
        let sessions = TmuxPlaceSessions(open: [openMain()])
        XCTAssertNil(history(place("main", "@2", "%3"), been: []).flipDestination(in: sessions))
    }
}
