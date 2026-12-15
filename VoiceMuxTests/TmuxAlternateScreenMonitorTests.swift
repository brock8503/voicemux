import XCTest

@testable import VoiceMux

/// A shown pane on its alternate screen (vim) gives the tall screen's client the rows above the toolbar: the
/// pane's scroll route says so at once, and tmux's `alternate_on` is asked to be sure.
@MainActor
final class TmuxAlternateScreenMonitorTests: XCTestCase {
    private typealias Topology = TmuxSessionController.TopologySnapshot

    func testTheQueryAsksForEachPanesAlternateFlag() {
        XCTAssertEqual(
            TmuxAlternateScreenMonitor.command(windowID: 3),
            "list-panes -t @3 -F '#{pane_id} #{alternate_on}'"
        )
    }

    func testTheReplyIsEachPanesFlag() {
        XCTAssertEqual(TmuxAlternateScreenMonitor.parse("%1 1\n%2 0\n"), [1: true, 2: false])
        XCTAssertEqual(TmuxAlternateScreenMonitor.parse(""), [:])
        XCTAssertNil(TmuxAlternateScreenMonitor.parse("%1 yes\n"))
        XCTAssertNil(TmuxAlternateScreenMonitor.parse("1 1\n"))
        XCTAssertNil(TmuxAlternateScreenMonitor.parse("%1;1\n"))
    }

    func testAWindowShownWholeShowsEveryPaneAndAZoomedOneItsActivePane() {
        let whole = TmuxAlternateScreenMonitor.shownPanes(in: topology(panes: [1, 2], active: 2, zoomed: false))
        XCTAssertEqual(whole?.windowID, 7)
        XCTAssertEqual(whole?.paneIDs, [1, 2])
        let zoomed = TmuxAlternateScreenMonitor.shownPanes(in: topology(panes: [1, 2], active: 2, zoomed: true))
        XCTAssertEqual(zoomed?.paneIDs, [2])
        XCTAssertNil(TmuxAlternateScreenMonitor.shownPanes(in: nil))
    }

    func testTmuxsAnswerSaysAShownPaneIsOnItsAlternateScreen() async throws {
        var asked: [String] = []
        let monitor = TmuxAlternateScreenMonitor(run: { asked.append($0); return "%1 0\n%2 1\n" })
        var changes = 0
        monitor.onChange = { changes += 1 }
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: false))
        try await waitUntil { monitor.isShownPaneOnAlternateScreen }
        XCTAssertEqual(asked, ["list-panes -t @7 -F '#{pane_id} #{alternate_on}'"])
        XCTAssertEqual(changes, 1)

        // Zoomed on the pane at its prompt, the screen shows no alternate screen.
        monitor.run = { _ in "%1 0\n%2 1\n" }
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: true))
        try await waitUntil { !monitor.isShownPaneOnAlternateScreen }
        XCTAssertEqual(changes, 2)
    }

    /// In a split, a full-screen program in a pane that isn't active leaves the client size to the active pane (the
    /// keyboard doesn't reflow the shell beside it); made active, or zoomed on, its flag is the active pane's.
    func testOnlyTheActivePanesAlternateScreenIsTheActivePanes() async throws {
        let monitor = TmuxAlternateScreenMonitor(run: { _ in "%1 0\n%2 1\n" })
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: false))
        try await waitUntil { monitor.isShownPaneOnAlternateScreen }
        XCTAssertFalse(monitor.isActivePaneOnAlternateScreen, "the shell pane is active")
        monitor.update(topology: topology(panes: [1, 2], active: 2, zoomed: false))
        try await waitUntil { monitor.isActivePaneOnAlternateScreen }
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: true))
        try await waitUntil { !monitor.isShownPaneOnAlternateScreen }
        XCTAssertFalse(monitor.isActivePaneOnAlternateScreen)
    }

    /// Each pane's own flag is told as it changes, even when the window as a whole stays on or off its alternate
    /// screen, so each pane's surface shows a full-screen program from its top.
    func testEachPanesFlagIsToldAsItChanges() async throws {
        let monitor = TmuxAlternateScreenMonitor(run: { _ in "%1 1\n%2 0\n" })
        var told: [Set<TmuxPaneID>] = []
        monitor.onPanesChange = { told.append(monitor.alternatePaneIDs) }
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: false))
        try await waitUntil { monitor.alternatePaneIDs == [1] }
        // The second pane goes to its alternate screen too: the window was already on one, its panes changed.
        monitor.run = { _ in "%1 1\n%2 1\n" }
        monitor.noteRoute(.viewport, of: 2)
        try await waitUntil { monitor.alternatePaneIDs == [1, 2] }
        XCTAssertEqual(told, [[1], [1, 2]])
    }

    /// A pause drops a pane's output until the recapture, which may have left its alternate screen: tmux is asked.
    func testAPauseAsksTmuxAgain() async throws {
        var reply = "%1 1\n"
        let monitor = TmuxAlternateScreenMonitor(run: { _ in reply })
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        try await waitUntil { monitor.alternatePaneIDs == [1] }

        reply = "%1 0\n"
        monitor.panePaused()
        try await waitUntil { monitor.alternatePaneIDs == [] }
    }

    func testTheRouteTakesEffectAtOnceAndTmuxsAnswerHasTheLastWord() async throws {
        var reply = "%1 1\n"
        let monitor = TmuxAlternateScreenMonitor(run: { _ in reply })
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        try await waitUntil { monitor.isShownPaneOnAlternateScreen }

        reply = "%1 0\n"
        monitor.noteRoute(.viewport, of: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen, "the viewport's route counted before tmux answered")
        try await waitUntil { !monitor.isShownPaneOnAlternateScreen }

        reply = "%1 1\n"
        monitor.noteRoute(.altScreenCursor, of: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen, "the alternate screen's route didn't count at once")

        // The mouse's route can be either screen: tmux says which.
        reply = "%1 0\n"
        monitor.noteRoute(.mouseReport, of: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        try await waitUntil { !monitor.isShownPaneOnAlternateScreen }
    }

    /// Ghostty reports the viewport's route on the alternate screen too, when the program turns off DECSET 1007 or
    /// asks for mouse events that aren't reported: a flip to it from the alternate screen's route changes nothing
    /// while tmux says the pane is still there, so the client isn't resized tall and back.
    func testTheViewportsRouteOnTheAlternateScreenKeepsItsRows() async throws {
        var asked = 0
        let monitor = TmuxAlternateScreenMonitor(run: { _ in asked += 1; return "%1 1\n" })
        var changes = 0
        monitor.onChange = { changes += 1 }
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        monitor.noteRoute(.altScreenCursor, of: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        XCTAssertEqual(changes, 1)

        monitor.noteRoute(.viewport, of: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        try await waitUntil { asked == 3 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        XCTAssertEqual(changes, 1, "the pane left its alternate screen and came back")
    }

    /// A window shown again keeps each pane's last known flag until tmux's answer replaces it: vim's pane doesn't
    /// read as off its alternate screen for a round trip, which spent its saved scroll place and slid it. A flag that
    /// went stale while the window was away (vim quit unseen) is put right by the answer.
    func testAWindowShownAgainKeepsItsPanesFlagsUntilTmuxAnswers() async throws {
        var reply = "%1 1\n"
        let monitor = TmuxAlternateScreenMonitor(run: { _ in reply })
        var told: [Set<TmuxPaneID>] = []
        monitor.onPanesChange = { told.append(monitor.alternatePaneIDs) }
        monitor.update(topology: twoWindows(active: 7))
        try await waitUntil { monitor.isShownPaneOnAlternateScreen }

        reply = "%2 0\n"
        monitor.update(topology: twoWindows(active: 8))
        try await Task.sleep(for: .milliseconds(50))
        monitor.run = { _ in try await Task.sleep(for: .seconds(10)); return "%1 1\n" }
        monitor.update(topology: twoWindows(active: 7))
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen, "vim's pane read as off its alternate screen before tmux answered")
        XCTAssertEqual(told, [[1]], "the pane's flag came and went")

        // vim quit while the window was away: tmux's answer puts the flag right.
        monitor.run = { _ in "%1 0\n" }
        monitor.update(topology: twoWindows(active: 8))
        monitor.update(topology: twoWindows(active: 7))
        try await waitUntil { !monitor.isShownPaneOnAlternateScreen }
        XCTAssertEqual(told, [[1], []])
    }

    /// A pane that closed is dropped at once, whatever its flag was.
    func testAClosedPanesFlagIsDropped() async throws {
        let monitor = TmuxAlternateScreenMonitor(run: { _ in "%1 1\n%2 0\n" })
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: false))
        try await waitUntil { monitor.alternatePaneIDs == [1] }
        monitor.run = { _ in try await Task.sleep(for: .seconds(10)); return "" }
        monitor.update(topology: topology(panes: [2], active: 2, zoomed: false))
        XCTAssertEqual(monitor.alternatePaneIDs, [])
        XCTAssertFalse(monitor.isShownPaneOnAlternateScreen)
    }

    func testAnAnswerToAnOlderQuestionIsDropped() {
        let monitor = TmuxAlternateScreenMonitor(run: { _ in throw CancellationError() })
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        monitor.noteRoute(.altScreenCursor, of: 1)
        // The first question's answer comes after the route's: it is older than what the route said.
        monitor.receive("%1 0\n", asked: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        monitor.receive("%1 0\n", asked: 2)
        XCTAssertFalse(monitor.isShownPaneOnAlternateScreen)
    }

    func testAnAnswerThatCantBeReadChangesNothing() {
        let monitor = TmuxAlternateScreenMonitor(run: { _ in throw CancellationError() })
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        monitor.noteRoute(.altScreenCursor, of: 1)
        monitor.receive("%1 maybe\n", asked: 2)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
    }

    func testALayoutChangeAloneAsksNothingButAPaneChangeAsks() async throws {
        var asked = 0
        let monitor = TmuxAlternateScreenMonitor(run: { _ in asked += 1; return "%1 0\n%2 0\n" })
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: false))
        try await waitUntil { asked == 1 }
        monitor.update(topology: topology(panes: [1, 2], active: 1, zoomed: false, height: 80))
        monitor.update(topology: topology(panes: [1, 2], active: 2, zoomed: false))
        try await waitUntil { asked == 2 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(asked, 2)
    }

    func testNothingIsAskedOnceStopped() async throws {
        var asked = 0
        let monitor = TmuxAlternateScreenMonitor(run: { _ in asked += 1; return "%1 1\n" })
        monitor.stop()
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        monitor.noteRoute(.mouseReport, of: 1)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(asked, 0)
        XCTAssertFalse(monitor.isShownPaneOnAlternateScreen)
    }

    /// A disconnect fails the question in flight after `stop`: that is no failure to log. One while running is.
    func testAQuestionThatFailsAfterStopLogsNothing() async throws {
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let monitor = TmuxAlternateScreenMonitor(run: { _ in
            try await Task.sleep(for: .milliseconds(50))
            throw URLError(.networkConnectionLost)
        })
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        monitor.stop()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(failures(in: store), 0)

        let running = TmuxAlternateScreenMonitor(run: { _ in throw URLError(.networkConnectionLost) })
        running.update(topology: topology(panes: [1], active: 1, zoomed: false))
        // The failure and its one retry's.
        try await waitUntil { self.failures(in: store) == 2 }
    }

    /// A question that fails is asked once more, so a route's flag doesn't stay for want of tmux's answer; a
    /// second failure isn't retried again.
    func testAFailedQuestionIsAskedOnceMore() async throws {
        var asked = 0
        let monitor = TmuxAlternateScreenMonitor(run: { _ in
            asked += 1
            // The route's question, the newest, fails; the topology's, older, is dropped when it comes.
            if asked == 2 { throw URLError(.timedOut) }
            return "%1 0\n"
        })
        monitor.update(topology: topology(panes: [1], active: 1, zoomed: false))
        monitor.noteRoute(.altScreenCursor, of: 1)
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        // Each failure logs a warning; under a loaded machine the retry can take seconds to come.
        try await waitUntil(timeout: .seconds(10)) { !monitor.isShownPaneOnAlternateScreen }
        XCTAssertEqual(asked, 3)

        var failing = 0
        let lost = TmuxAlternateScreenMonitor(run: { _ in failing += 1; throw URLError(.timedOut) })
        lost.update(topology: topology(panes: [1], active: 1, zoomed: false))
        try await waitUntil(timeout: .seconds(10)) { failing == 2 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(failing, 2, "a failed retry was asked again")
    }

    private func failures(in store: VoiceMuxLogStore) -> Int {
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").filter { $0.contains(" alternateScreen.queryFailed ") }.count
    }

    private func twoWindows(active: TmuxWindowID) -> Topology {
        Topology(
            sessionName: "main",
            windows: [
                .init(id: 7, name: "a", active: active == 7, zoomed: false, width: 50, height: 40, activePaneID: 1),
                .init(id: 8, name: "b", active: active == 8, zoomed: false, width: 50, height: 40, activePaneID: 2),
            ],
            panes: [(1, 7), (2, 8)].map {
                .init(
                    id: $0.0, windowID: $0.1, x: 0, y: 0, width: 50, height: 40, columns: 50, rows: 40,
                    currentCommand: "", currentPath: "", phase: .live
                )
            },
            activeWindowID: active
        )
    }

    private func topology(
        panes: [TmuxPaneID],
        active: TmuxPaneID,
        zoomed: Bool,
        height: UInt32 = 40
    ) -> Topology {
        Topology(
            sessionName: "main",
            windows: [
                .init(id: 7, name: "w", active: true, zoomed: zoomed, width: 50, height: height, activePaneID: active),
            ],
            panes: panes.map {
                .init(
                    id: $0, windowID: 7, x: 0, y: 0, width: 50, height: height, columns: 50, rows: height,
                    currentCommand: "", currentPath: "", phase: .live
                )
            },
            activeWindowID: 7
        )
    }

    private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out")
    }
}
