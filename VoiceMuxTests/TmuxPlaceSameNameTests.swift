import XCTest
@testable import VoiceMux

/// History routes a place by the connection it was recorded in, not by its session's name alone: two connections
/// showing sessions of one name each keep their own places, connected, with their windows' names and numbers.
final class TmuxPlaceSameNameTests: XCTestCase {
    private let server = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 1000)

    /// Session "init" with one window, `window`, named `name`, its one pane `pane`.
    private func topology(
        _ window: TmuxWindowID, _ name: String, pane: TmuxPaneID
    ) -> TmuxSessionController.TopologySnapshot {
        TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [TmuxPlaceNavigationTests.window(window, name, active: pane)],
            panes: [TmuxPlaceNavigationTests.pane(pane, in: window)],
            activeWindowID: window
        )
    }

    private func history(been places: [TmuxPlace], at current: TmuxPlace) -> TmuxPlaceHistory {
        var history = TmuxPlaceHistory()
        for (step, place) in (places.reversed() + [current]).enumerated() {
            history.arrive(at: place, now: Date(timeIntervalSinceReferenceDate: Double(step * 2)))
            history.settle(now: Date(timeIntervalSinceReferenceDate: Double(step * 2 + 2)))
        }
        return history
    }

    private func place(_ window: String, in workspace: UUID?) -> TmuxPlace {
        TmuxPlace(serverID: server, sessionName: "init", windowID: window, paneID: "%" + window.dropFirst(),
                  workspaceID: workspace)
    }

    /// Two connections show "init"; the place's window is in the second's. It opens there, with that window's name.
    func testAPlaceOpensInTheConnectionItWasRecordedIn() {
        let first = UUID(), second = UUID()
        let sessions = TmuxPlaceSessions(open: [
            .init(id: first, serverID: server, sessionName: "init", topology: topology(1, "editor", pane: 1)),
            .init(id: second, serverID: server, sessionName: "init", topology: topology(5, "coinflip", pane: 5))
        ])
        let entries = history(been: [place("@5", in: second)], at: place("@1", in: first))
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.route), [.active(second)])
        XCTAssertEqual(entries.map(\.windowName), ["coinflip"])
        XCTAssertEqual(entries.map(\.isConnected), [true])
    }

    /// A place saved before places kept their connection still finds the open session that has its window.
    func testAnOlderPlaceFindsTheOpenSessionWithItsWindow() {
        let first = UUID(), second = UUID()
        let sessions = TmuxPlaceSessions(open: [
            .init(id: first, serverID: server, sessionName: "init", topology: topology(1, "editor", pane: 1)),
            .init(id: second, serverID: server, sessionName: "init", topology: topology(5, "coinflip", pane: 5))
        ])
        let entries = history(been: [place("@5", in: nil)], at: place("@1", in: first))
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.route), [.active(second)])
        XCTAssertEqual(entries.map(\.windowName), ["coinflip"])
    }

    /// The connection a place was recorded in is open, but in the background with no windows yet, and its saved
    /// name isn't tmux's ("work", moved to "init" by a switch in tmux). Its places stay connected, not the saved
    /// "init" workspace's, dimmed.
    func testAPlaceInABackgroundConnectionUnderAnotherNameStaysConnected() {
        let background = UUID(), shown = UUID()
        let saved = SavedWorkspace(serverID: server, sessionName: "init")
        let sessions = TmuxPlaceSessions(
            open: [
                .init(id: shown, serverID: server, sessionName: "other", topology: nil),
                .init(id: background, serverID: server, sessionName: "work", topology: nil)
            ],
            saved: [saved]
        )
        let entries = history(been: [place("@5", in: background)], at: place("@1", in: shown))
            .navigationEntries(in: sessions, labels: [:], now: now)
        XCTAssertEqual(entries.map(\.route), [.active(background)])
        XCTAssertEqual(entries.map(\.isConnected), [true])
    }

    /// A place's connection is kept when saved, and a place saved without one still loads.
    func testAPlaceKeepsItsConnectionWhenSaved() throws {
        let workspace = UUID()
        let saved = try JSONEncoder().encode(place("@5", in: workspace))
        XCTAssertEqual(try JSONDecoder().decode(TmuxPlace.self, from: saved).workspaceID, workspace)
        let older = Data(#"{"serverID":"\#(server)","sessionName":"init","windowID":"@5","paneID":"%5"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(TmuxPlace.self, from: older).workspaceID)
    }

    /// A history saved before places kept their connection: the same pane recorded again with one is one place,
    /// not a second copy, so Flip goes to the place before it and History lists each pane once.
    func testALegacyPlaceAndTheSamePaneWithItsConnectionAreOnePlace() {
        let workspace = UUID()
        var history = history(been: [place("@5", in: nil)], at: place("@1", in: nil))
        history.arrive(at: place("@1", in: workspace), now: Date(timeIntervalSinceReferenceDate: 100))
        history.settle(now: Date(timeIntervalSinceReferenceDate: 102))
        XCTAssertEqual(history.places, [place("@5", in: nil)])
        XCTAssertEqual(history.flipTarget, place("@5", in: nil))
        XCTAssertEqual(history.current?.workspaceID, workspace)

        history.arrive(at: place("@5", in: workspace), now: Date(timeIntervalSinceReferenceDate: 104))
        history.settle(now: Date(timeIntervalSinceReferenceDate: 106))
        XCTAssertEqual(history.places, [place("@1", in: workspace)])
        XCTAssertEqual(history.current, place("@5", in: workspace))
    }

    /// The same pane seen in two connections stays two places.
    func testThePaneInTwoConnectionsIsTwoPlaces() {
        let first = UUID(), second = UUID()
        let history = history(been: [place("@5", in: first)], at: place("@5", in: second))
        XCTAssertEqual(history.places, [place("@5", in: first)])
        XCTAssertEqual(history.current, place("@5", in: second))
    }
}
