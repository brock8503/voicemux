import XCTest
@testable import VoiceMux

/// The UI tests' tmux server answers like tmux, so windows and panes can change under them.
final class SimulatedTmuxServerTests: XCTestCase {
    private func server() -> SimulatedTmuxServer {
        SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
            .init(id: 1, index: 3, name: "logs", panes: [4]),
        ])
    }

    func testLayoutChecksumMatchesTmux() {
        // The checksums in the attach transcript and controller tests, which tmux wrote.
        XCTAssertEqual(SimulatedTmuxServer.checksum("83x44,0,0,0"), "b7dd")
        XCTAssertEqual(SimulatedTmuxServer.checksum("83x44,0,0{41x44,0,0,1,41x44,42,0,2}"), "9c1f")
    }

    /// The canned attach most UI tests get (`uiTestingTmuxTranscript`) is at the size the client starts at, as tmux
    /// sizes the window for its only client; without one it keeps 83x44.
    func testTheCannedAttachIsAtTheClientsSize() async throws {
        let fixed = String(decoding: VoiceMuxAppDependencies.uiTestingTmuxTranscript(), as: UTF8.self)
        XCTAssertTrue(fixed.contains("$42 @0 1 %0 83 44 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 window-0\n"), fixed)
        XCTAssertTrue(fixed.contains("%0;83;44;"), fixed)

        let sized = String(decoding: VoiceMuxAppDependencies.uiTestingTmuxTranscript(columns: 50, rows: 30), as: UTF8.self)
        let layout = SimulatedTmuxServer.checksum("50x30,0,0,0") + ",50x30,0,0,0"
        XCTAssertTrue(sized.contains("$42 @0 1 %0 50 30 \(layout) \(layout) window-0\n"), sized)
        XCTAssertTrue(sized.contains("%0;50;30;0;0;1;"), sized)
        XCTAssertTrue(sized.contains(";29;8,16;zsh;"), "the cursor's row is the last: \(sized)")

        let transport = DeterministicTmuxControlTransport { viewport in
            [VoiceMuxAppDependencies.uiTestingTmuxTranscript(
                columns: viewport?.columns ?? 83, rows: viewport?.rows ?? 44
            )]
        }
        try await transport.start(initialViewport: TmuxControlViewport(columns: 50, rows: 30, pixelWidth: 0, pixelHeight: 0))
        var iterator = transport.receivedBytes.makeAsyncIterator()
        let first = try await iterator.next().map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(first, sized)
    }

    func testEachCommandOfALineGetsItsOwnReply() {
        var tmux = server()
        let answer = tmux.answer("display-message -p '#{version}' ; capture-pane -p -t %0")
        XCTAssertEqual(answer, "%begin 1 2 1\n3.1\n%end 1 2 1\n%begin 1 3 1\n%end 1 3 1\n")
    }

    func testClientQueriesAgreeOnThisClientsNameAndSession() {
        var tmux = server()
        XCTAssertEqual(tmux.answer("display-message -p '#{client_name}'"), "%begin 1 2 1\n/dev/pts/0\n%end 1 2 1\n")
        let own = tmux.answer("display-message -p '#{client_name}\t#{session_id}'")
        XCTAssertEqual(own, "%begin 1 3 1\n/dev/pts/0\t$42\n%end 1 3 1\n")
        let listed = tmux.answer("list-clients -F '#{client_name}\t#{session_id}'")
        XCTAssertEqual(listed, "%begin 1 4 1\n/dev/pts/0\t$42\n%end 1 4 1\n")
    }

    /// The menu's session Rename reads back tmux's name for the session; Detach Others lists this session's clients.
    func testRenameSessionAndListClients() {
        var tmux = server()
        XCTAssertEqual(tmux.answer("rename-session -- 'work'"), "%begin 1 2 1\n%end 1 2 1\n")
        XCTAssertEqual(tmux.answer("display-message -p '#{session_name}'"), "%begin 1 3 1\nwork\n%end 1 3 1\n")
        XCTAssertEqual(
            tmux.answer("list-clients -F '#{client_name}\t#{session_id}'"), "%begin 1 4 1\n/dev/pts/0\t$42\n%end 1 4 1\n"
        )
    }

    /// A test that needs other clients on the session names how many; Detach Others detaches them by name.
    func testOtherClientsAreListedUntilDetached() throws {
        var tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS": "1",
        ]))
        let list = "list-clients -F '#{client_name}\t#{session_id}'"
        XCTAssertEqual(tmux.answer(list), "%begin 1 2 1\n/dev/pts/0\t$42\n/dev/pts/1\t$42\n%end 1 2 1\n")
        _ = tmux.answer("detach-client -t '/dev/pts/1'")
        XCTAssertEqual(tmux.answer(list), "%begin 1 4 1\n/dev/pts/0\t$42\n%end 1 4 1\n")
        XCTAssertEqual(tmux.answer("display-message -p '#{session_id}'"), "%begin 1 5 1\n$42\n%end 1 5 1\n")
    }

    func testListsWindowsAndIndexes() {
        var tmux = server()
        let windows = tmux.answer("list-windows -F '#{session_id} #{window_id} #{window_active} #{pane_id} #{window_width} #{window_height} #{window_layout} #{window_visible_layout} #{window_name}'")
        let split = SimulatedTmuxServer.checksum("83x44,0,0{41x44,0,0,0,41x44,42,0,1}") + ",83x44,0,0{41x44,0,0,0,41x44,42,0,1}"
        XCTAssertTrue(windows.contains("$42 @0 1 %0 83 44 \(split) \(split) window-0\n"), windows)
        XCTAssertTrue(windows.contains("$42 @1 0 %4 83 44 "), windows)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_index}'").contains("@0 0\n@1 3\n"))
    }

    func testPaneTitlesNameEveryPaneItsShell() {
        var tmux = server()
        let answer = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        XCTAssertEqual(answer, "%begin 1 2 1\n%0 0 0\t\tzsh\tzsh\n%1 0 1\t\tzsh\tzsh\n%4 3 0\t\tzsh\tzsh\n%end 1 2 1\n")
        let reply = "%0 0 0\t\tzsh\tzsh\n%1 0 1\t\tzsh\tzsh\n%4 3 0\t\tzsh\tzsh\n"
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneTitles(reply).count, 3)
        XCTAssertEqual(TmuxTerminalScreenAdapter.parsePaneTitles(reply)[TmuxPaneID(rawValue: 0)], "zsh")
        XCTAssertTrue(TmuxTerminalScreenAdapter.parsePaneAgentStates(reply).isEmpty)
    }

    /// select-pane -T titles the pane, as tmux does, without selecting it; the titles query reads the new title.
    func testSelectPaneTitleRenamesWithoutSelecting() {
        var tmux = server()
        let renamed = tmux.answer("select-pane -t %1 -T 'logs'")
        XCTAssertFalse(renamed.contains("%window-pane-changed"), renamed)
        let titles = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        let line = titles.split(separator: "\n").first { $0.hasPrefix("%1 ") }.map(String.init)
        XCTAssertEqual(line.map { $0 + "\n" }?.hasSuffix("\tlogs\n"), true, titles)
        XCTAssertTrue(titles.contains("%0 0 0\t\tzsh\tzsh\n"), "another pane kept its title: \(titles)")
    }

    func testPaneMetadataNamesEachPanesCommandAndFolder() {
        var tmux = server()
        let answer = tmux.answer("list-panes -t @0 -F '#{pane_id};#{pane_current_command};#{pane_current_path}'")
        XCTAssertEqual(answer, "%begin 1 2 1\n%0;zsh;/home/demo\n%1;zsh;/home/demo\n%end 1 2 1\n")
    }

    /// A recapture asks for one pane's state with display-message, in list-panes' format; tmux prints that
    /// pane's line, the same as list-panes does.
    func testARecapturesPaneStateIsThePanesListPanesLine() {
        var tmux = server()
        let format = "'#{pane_id};#{pane_width};#{pane_height};#{cursor_x};#{cursor_y}'"
        let listed = tmux.answer("list-panes -s -F \(format)")
        let paneLine = try? XCTUnwrap(listed.split(separator: "\n").first { $0.hasPrefix("%1;") })
        XCTAssertEqual(
            tmux.answer("display-message -p -t %1 -F \(format)"),
            "%begin 1 3 1\n\(paneLine ?? "")\n%end 1 3 1\n"
        )
        XCTAssertEqual(tmux.answer("display-message -p -t %9 -F \(format)"), "%begin 1 4 1\n%end 1 4 1\n")
    }

    func testNewWindowIsAddedAndShown() {
        var tmux = server()
        let answer = tmux.answer("new-window -n 'tests'")
        XCTAssertTrue(answer.afterReply == "%session-window-changed $42 @2\n%window-add @2\n", answer)
        XCTAssertEqual(tmux.windows.map { "@\($0.id):\($0.index)" }, ["@0:0", "@2:1", "@1:3"]) // tmux 3.8: first gap
        XCTAssertEqual(tmux.windows[1].name, "tests")
        XCTAssertEqual(tmux.windows[1].panes, [5])
        XCTAssertEqual(tmux.activeWindow, 2)
    }

    // MARK: Key bindings

    func testTheDefaultKeysAreTmuxsOwn() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("show-options -gv prefix").contains("\nC-b\n%end"))
        let table = TmuxPrefixKeyTable.parse(
            prefix: "C-b", prefix2: "None", repeatTime: "500",
            listKeys: tmux.answer("list-keys -T prefix")
        )
        XCTAssertEqual(table.binding(for: TmuxKey(tmuxName: "\"")!)?.commands, ["split-window"])
        XCTAssertEqual(table.binding(for: TmuxKey(tmuxName: "[")!)?.commands, ["copy-mode"])
    }

    func testACustomConfigMovesThePrefixAndBindsItsOwnKeys() throws {
        var tmux = server()
        tmux.keys = .custom
        XCTAssertTrue(tmux.answer("show-options -gv prefix").contains("\nC-a\n%end"))
        XCTAssertTrue(tmux.answer("show-options -gv prefix2").contains("\nNone\n%end"))
        XCTAssertTrue(tmux.answer("show-options -gv repeat-time").contains("\n500\n%end"))
        let listed = tmux.answer("list-keys -T prefix")
        XCTAssertTrue(listed.contains("split-window -h"))
        XCTAssertTrue(listed.contains("select-pane -L"))
        XCTAssertFalse(tmux.answer("list-keys -T root").contains("bind-key"))
    }

    func testSplitWindowAddsAPaneAfterTheTargetAndSelectsIt() {
        var tmux = server()
        let answer = tmux.answer("split-window -t %0 -h")
        XCTAssertTrue(answer.afterReply.hasPrefix("%layout-change @0 "), answer)
        XCTAssertTrue(answer.contains("%window-pane-changed @0 %5\n"), answer)
        XCTAssertEqual(tmux.windows.first?.panes, [0, 5, 1])
    }

    func testSplitWindowWithoutATargetSplitsTheActivePane() {
        var tmux = server()
        _ = tmux.answer("select-pane -t %1")
        _ = tmux.answer("split-window -h")
        XCTAssertEqual(tmux.windows.first?.panes, [0, 1, 5])
    }

    func testSelectPaneByDirectionMovesToTheNeighbour() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("select-pane -t %1 -L").afterReply.hasPrefix("%window-pane-changed @0 %0\n"))
        XCTAssertTrue(tmux.answer("select-pane -t %0 -R").afterReply.hasPrefix("%window-pane-changed @0 %1\n"))
        XCTAssertTrue(tmux.answer("select-pane -t %0 -L").afterReply.isEmpty)
    }

    /// As tmux 3.8 tells a control client of another session: a new one's window, unlinked from this client's
    /// session, before the sessions changed; a killed one's window going after it. The UI tests' listing follows.
    func testAnotherSessionMadeOrKilledSaysTheSessionsChanged() {
        var tmux = server()
        let name = "made-\(UUID().uuidString.prefix(8))"
        let made = tmux.answer("new-session -d -s '\(name)'")
        XCTAssertTrue(made.afterReply == "%unlinked-window-add @901\n%sessions-changed\n", made)
        XCTAssertEqual(SimulatedSessionChanges.shared.applied(to: ["first"]), ["first", name])

        let killed = tmux.answer("kill-session -t '=\(name)'")
        XCTAssertTrue(killed.afterReply == "%sessions-changed\n%unlinked-window-close @901\n", killed)
        XCTAssertEqual(SimulatedSessionChanges.shared.applied(to: ["first"]), ["first"])
    }

    func testKillingAPaneRelaysTheWindowOrClosesIt() {
        var tmux = server()
        XCTAssert(tmux.notes("kill-pane -t %1").hasPrefix("%layout-change @0 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 *\n"))
        let closed = tmux.answer("kill-pane -t %0")
        XCTAssertTrue(closed.afterReply.hasPrefix("%session-window-changed $42 @1\n%window-close @0\n"), closed)
        XCTAssertEqual(tmux.activeWindow, 1)
    }

    func testJoinPaneMovesThePaneToTheTargetsWindow() {
        var tmux = server()
        let joined = tmux.answer("join-pane -d -s %1 -t %4")
        XCTAssertTrue(joined.contains("%layout-change @0 "), joined)
        XCTAssertTrue(joined.contains("%layout-change @1 "), joined)
        let titles = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        XCTAssertTrue(titles.contains("%0 0 0\t"), titles)
        XCTAssertTrue(titles.contains("%4 3 0\t"), titles)
        XCTAssertTrue(titles.contains("%1 3 1\t"), titles)
        XCTAssertFalse(titles.contains("%1 0 "), "window 0 keeps only %0: \(titles)")
        XCTAssertEqual(tmux.activeWindow, 0, "-d keeps the client on its window")
    }

    /// move-window -d -t :N gives the window number N, keeping its id; a number another window has is refused.
    func testMoveWindowChangesItsIndex() {
        var tmux = server()
        let moved = tmux.answer("move-window -d -s @1 -t :5")
        XCTAssertTrue(
            moved.afterReply == "%window-add @1\n%session-window-changed $42 @0\n%window-close @1\n",
            "tmux 3.8's notifications for a move: \(moved)"
        )
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_index}'").contains("@0 0\n@1 5\n"))
        XCTAssertTrue(tmux.answer("move-window -d -s @1 -t :0").afterReply.isEmpty, "a refused move tells nothing")
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_index}'").contains("@0 0\n@1 5\n"), "took a number in use")
        XCTAssertEqual(tmux.activeWindow, 0, "-d keeps the client on its window")
    }

    /// swap-window trades two windows' numbers, each keeping its id, and lists them in their new order. As tmux 3.8
    /// does, the client keeps its window number without `-d`, silently on the window that now has it, and a
    /// select-window brings it back to the window it showed.
    func testSwapWindowSwapsIndexes() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("swap-window -s @1 -t @0").afterReply.isEmpty, "a swap adds and closes nothing")
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_index}'").contains("@1 0\n@0 3\n"))
        let titles = tmux.answer(TmuxTerminalScreenAdapter.paneTitlesCommand)
        XCTAssertTrue(titles.contains("%4 0 0\t"), titles)
        XCTAssertTrue(titles.contains("%0 3 0\t"), titles)
        XCTAssertEqual(tmux.activeWindow, 1, "the client stayed on window number 0, which logs now has")
        XCTAssertTrue(tmux.answer("select-window -t @0").afterReply.hasPrefix("%session-window-changed $42 @0\n"))
        XCTAssertEqual(tmux.activeWindow, 0)
    }

    /// Without `-d` a swap of two windows off screen leaves the client where it is and tells nothing.
    func testSwappingBackgroundWindowsLeavesTheClient() {
        var tmux = SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0]),
            .init(id: 1, index: 3, name: "logs", panes: [1]),
            .init(id: 2, index: 4, name: "build", panes: [2]),
        ])
        XCTAssertTrue(tmux.answer("swap-window -s @1 -t @2").afterReply.isEmpty)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_index}'").contains("@0 0\n@2 3\n@1 4\n"))
        XCTAssertEqual(tmux.activeWindow, 0)
    }

    /// With `-d`, tmux 3.8 puts the client on the source window at its new number, telling it only when that
    /// number isn't the one the client was on.
    func testSwapWindowWithDSelectsTheSource() {
        var background = SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "window-0", panes: [0]),
            .init(id: 1, index: 3, name: "logs", panes: [1]),
            .init(id: 2, index: 4, name: "build", panes: [2]),
        ])
        XCTAssertTrue(background.answer("swap-window -d -s @1 -t @2").afterReply == "%session-window-changed $42 @1\n")
        XCTAssertEqual(background.activeWindow, 1)

        var shown = server()
        XCTAssertTrue(shown.notes("swap-window -d -s @1 -t @0").isEmpty, "the client's number didn't change")
        XCTAssertEqual(shown.activeWindow, 1)
    }

    func testSelectLayoutAnswersWithALayoutChange() {
        var tmux = server()
        let answer = tmux.answer("select-layout -t @0 tiled")
        XCTAssertTrue(answer.afterReply.hasPrefix("%layout-change @0 "), answer)
        XCTAssertTrue(tmux.answer("select-layout -t @9 tiled").afterReply.isEmpty, "no window, no change")
    }

    /// As tmux 3.8 does: select-pane makes the pane its window's active pane, and shows no other window, so a
    /// client can pick a window's pane before it selects the window.
    func testSelectingAPaneInAnotherWindowKeepsTheWindowShown() {
        var tmux = server()
        XCTAssertTrue(tmux.answer("select-window -t @1").afterReply.hasPrefix("%session-window-changed $42 @1\n"))
        let selected = tmux.answer("select-pane -t %1")
        XCTAssertTrue(selected.afterReply.hasPrefix("%window-pane-changed @0 %1\n"), selected)
        XCTAssertFalse(selected.contains("%session-window-changed"), selected)
        XCTAssertEqual(tmux.activeWindow, 1)
    }

    func testZoomingShowsOnlyThePaneAndSelectingWithZKeepsIt() {
        var tmux = server()
        let split = SimulatedTmuxServer.checksum("83x44,0,0{41x44,0,0,0,41x44,42,0,1}") + ",83x44,0,0{41x44,0,0,0,41x44,42,0,1}"
        let onFirst = SimulatedTmuxServer.checksum("83x44,0,0,0") + ",83x44,0,0,0"
        let onSecond = SimulatedTmuxServer.checksum("83x44,0,0,1") + ",83x44,0,0,1"

        let zoom = tmux.answer("resize-pane -t %0 ; resize-pane -Z -t %0")
        XCTAssertTrue(zoom.contains("%layout-change @0 \(split) \(onFirst) *Z\n"), zoom)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_zoomed_flag} '").contains("@0 1 \n"))
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%0;83;44;"))

        let moved = tmux.answer("select-pane -Z -t %1")
        XCTAssertTrue(moved.afterReply.hasPrefix(
            "%layout-change @0 \(split) \(split) *\n%window-pane-changed @0 %1\n%layout-change @0 \(split) \(onSecond) *Z\n"
        ), "tmux unzooms the window first: \(moved)")
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%1;83;44;"))

        let unzoomed = tmux.answer("select-pane -t %0")
        XCTAssertTrue(unzoomed.contains("%layout-change @0 \(split) \(split) *\n"), unzoomed)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_zoomed_flag} '").contains("@0 0 \n"))
    }

    func testAWindowOfOnePaneDoesNotZoom() {
        var tmux = server()
        XCTAssertFalse(tmux.answer("resize-pane -Z -t %4").contains("%layout-change"))
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_id} #{window_zoomed_flag} '").contains("@1 0 \n"))
    }

    /// A pane runs the program its redraws model, as tmux names it, so the app tells a shell from a program that
    /// reprints: pi for rulers, Claude Code for Ink, a shell otherwise; a pane given its own program runs that.
    func testAPaneRunsTheProgramItsRedrawsModel() {
        XCTAssertEqual(server().paneCommand(of: 0), "zsh")
        XCTAssertEqual(redrawingServer("rulers=800").paneCommand(of: 1), "pi")
        XCTAssertEqual(redrawingServer("ink_live=12").paneCommand(of: 0), "claude")
        var given = redrawingServer("ink_live=12")
        given.paneCommands = [4: "vim"]
        XCTAssertEqual(given.paneCommand(of: 4), "vim")
    }

    // MARK: Redraws

    /// A server that follows the client's size, with each pane's `lines` lines printed.
    private func redrawingServer(_ list: String, lines: Int = 0, reprintMilliseconds: Int? = nil) -> SimulatedTmuxServer {
        var tmux = server()
        tmux.followsClientSize = true
        tmux.scrollbackLines = lines
        tmux.redraw = .init(list: list, reprintMilliseconds: reprintMilliseconds)
        return tmux
    }

    /// The `%output` data `text` sends `pane`, joined across its lines.
    private func output(_ text: String, of pane: UInt64) -> String {
        text.split(separator: "\n").compactMap { line in
            line.hasPrefix("%output %\(pane) ") ? String(line.dropFirst("%output %\(pane) ".count)) : nil
        }.joined()
    }

    /// `alt_chunks` splits a full-screen program's repaint into parts, the clear with the first; with `footer` its last
    /// row comes first; a count under two, or no gap, sends it whole.
    func testAFullScreenRepaintComesInTheChunksAsked() throws {
        let whole = redrawingServer("alt=editor")
        XCTAssertEqual(whole.alternateScreenParts(of: 0, width: 80), [whole.alternateScreen(of: 0, width: 80)])
        XCTAssertNil(redrawingServer("alt_chunks=1:60").redraw.altChunks)
        XCTAssertNil(redrawingServer("alt_chunks=3").redraw.altChunks)

        let chunked = redrawingServer("alt=editor,alt_chunks=3:60")
        XCTAssertEqual(chunked.redraw.altChunks, .init(count: 3, gap: .milliseconds(60)))
        let parts = chunked.alternateScreenParts(of: 0, width: 80)
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(parts[0].hasPrefix("\\033[H\\033[2J\\033[1;1Hpane 0 alternate row 1"), parts[0])
        XCTAssertEqual(parts.joined(), chunked.alternateScreen(of: 0, width: 80))

        let footer = redrawingServer("alt=editor,alt_chunks=3:60:footer")
        XCTAssertEqual(footer.redraw.altChunks?.footerFirst, true)
        let rows = footer.rows
        XCTAssertTrue(
            try XCTUnwrap(footer.alternateScreenParts(of: 0, width: 80).first)
                .hasPrefix("\\033[H\\033[2J\\033[\(rows);1Hpane 0 alternate row \(rows)")
        )
    }

    func testRedrawsComeFromTheEnvironment() throws {
        let tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "reprint_on_resize,clear_3j_after=4,straddle_live=34,sync_block=3000,"
                + "spinner_fps=12,alternate_after=5.5,wide_client_after=6,unknown=1",
            "VOICEMUX_UI_TEST_TMUX_REPRINT_MS": "900",
        ]))
        XCTAssertTrue(tmux.followsClientSize)
        XCTAssertTrue(tmux.redraw.reprintsOnResize)
        XCTAssertEqual(tmux.redraw.clearAfter, .seconds(4))
        XCTAssertEqual(tmux.redraw.straddleRows, 34)
        XCTAssertEqual(tmux.redraw.syncBlock, .milliseconds(3000))
        XCTAssertEqual(tmux.redraw.spinnerFPS, 12)
        XCTAssertEqual(tmux.redraw.alternateAfter, .milliseconds(5500))
        XCTAssertEqual(tmux.redraw.wideClientAfter, .seconds(6))
        XCTAssertEqual(tmux.redraw.reprintPacing, .milliseconds(900))

        let defaults = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "",
        ]))
        XCTAssertTrue(defaults.followsClientSize)
        XCTAssertEqual(defaults.redraw, .init())
        XCTAssertEqual(defaults.redraw.reprintPacing, .milliseconds(1500))

        // Without redraws the server still takes the client's size, as tmux does for its only client.
        let plain = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
        ]))
        XCTAssertTrue(plain.followsClientSize)

        // A test that needs the windows held at their own width, as another client would, opts out.
        let fixed = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_FIXED_SIZE": "1",
        ]))
        XCTAssertFalse(fixed.followsClientSize)
    }

    func testTheClientsSizeResizesEveryWindow() {
        var tmux = redrawingServer("")
        let answer = tmux.answer("refresh-client -C 100x30")
        let split = SimulatedTmuxServer.checksum("100x30,0,0{49x30,0,0,0,50x30,50,0,1}") + ",100x30,0,0{49x30,0,0,0,50x30,50,0,1}"
        let single = SimulatedTmuxServer.checksum("100x30,0,0,4") + ",100x30,0,0,4"
        let changes = "%layout-change @0 \(split) \(split) *\n%layout-change @1 \(single) \(single) \n"
        XCTAssertEqual(answer, "%begin 1 2 1\n%end 1 2 1\n" + changes)
        XCTAssertEqual([tmux.columns, tmux.rows], [100, 30])
        XCTAssertEqual(tmux.resizes, 1)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_layout}'").contains("$42 @1 0 %4 100 30 "))
        XCTAssertTrue(tmux.answer("list-panes -t @1").contains("%4;100;30;0;0;1;;;;0;"))
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%1;50;30;"))
        // The same size again changes nothing, as in tmux.
        XCTAssertFalse(tmux.answer("refresh-client -C 100x30").contains("%layout-change"))
        XCTAssertEqual(tmux.resizes, 1)
    }

    func testAServerThatDoesNotFollowTheClientKeepsItsSize() {
        var tmux = server()
        XCTAssertEqual(tmux.answer("refresh-client -C 100x30"), "%begin 1 2 1\n%end 1 2 1\n")
        XCTAssertEqual(tmux.clientSize?.columns, 100)
        XCTAssertEqual(tmux.clientSize?.rows, 30)
        XCTAssertTrue(tmux.answer("list-windows -F '#{window_layout}'").contains("$42 @1 0 %4 83 44 "))
    }

    /// `VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE`: the windows keep their own size, and take the client's last one only
    /// when `takeClientSize` gives it them (the transport does, that long after the attach), with a layout change.
    func testALateClientSizeIsHeldUntilItIsTaken() throws {
        var tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE": "2.5",
        ]))
        XCTAssertEqual(tmux.lateClientSize, .milliseconds(2500))
        XCTAssertFalse(tmux.answer("refresh-client -C 50x33").contains("%layout-change"))
        XCTAssertFalse(tmux.answer("refresh-client -C 50x83").contains("%layout-change"))
        XCTAssertEqual(tmux.columns, 83)
        XCTAssertEqual(tmux.rows, 44)

        let single = SimulatedTmuxServer.checksum("50x83,0,0,0") + ",50x83,0,0,0"
        XCTAssertEqual(tmux.takeClientSize(), "%layout-change @0 \(single) \(single) *\n")
        XCTAssertEqual(tmux.resizes, 1)
        // From then on the client's size is taken as it comes.
        XCTAssertTrue(tmux.answer("refresh-client -C 50x40").contains("%layout-change"))
        XCTAssertEqual(tmux.rows, 40)
        XCTAssertEqual(tmux.takeClientSize(), "")
    }

    /// A pane grown taller late keeps its cursor under its last line, as tmux does, not on the new bottom row with
    /// the lines above the screen.
    func testAPaneGrownLateKeepsItsCursorUnderItsLastLine() throws {
        var tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "40",
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE": "2",
        ]))
        tmux.hasPrinted = true
        _ = tmux.answer("refresh-client -C 83x83")
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%0;83;44;0;40;1;"))
        XCTAssertFalse(tmux.takeClientSize().isEmpty)
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%0;83;83;0;40;1;"))

        // Lines that fill the pane leave the cursor on its bottom row, the rest history.
        _ = tmux.answer("refresh-client -C 83x30")
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%0;83;30;0;29;1;"))
    }

    /// With `VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY=1` the width follows the client at once, and the height late.
    func testALateClientHeightKeepsOnlyTheRows() throws {
        var tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE": "3",
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY": "1",
        ]))
        XCTAssertTrue(tmux.answer("refresh-client -C 50x83").contains("%layout-change"))
        XCTAssertEqual(tmux.columns, 50)
        XCTAssertEqual(tmux.rows, 44)
        XCTAssertFalse(tmux.answer("refresh-client -C 50x80").contains("%layout-change"))
        XCTAssertTrue(tmux.takeClientSize().contains("%layout-change"))
        XCTAssertEqual(tmux.rows, 80)
    }

    /// Without the option the client's size is never held.
    func testWithoutALateClientSizeNothingIsHeld() throws {
        let tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY": "1",
        ]))
        XCTAssertNil(tmux.lateClientSize)
        XCTAssertNil(tmux.clientSizeHold)
    }

    func testAResizeReprintsEveryPaneAfterAClearOfItsScreenAndHistory() {
        var tmux = redrawingServer("reprint_on_resize", lines: 30, reprintMilliseconds: 300)
        _ = tmux.answer("refresh-client -C 100x30")
        let redraws = tmux.redrawAfterResize()
        // Ink's 150 ms wait, then a part every 50 ms over the 300 ms pacing.
        XCTAssertEqual(redraws.map(\.0), [.milliseconds(150)] + Array(repeating: .milliseconds(50), count: 5))
        let text = redraws.map(\.1).joined()
        for pane: UInt64 in [0, 1, 4] {
            let lines = (1...30).map { "pane \(pane) line \($0)\\015\\012" }.joined()
            XCTAssertEqual(output(text, of: pane), "\\033[2J\\033[3J\\033[H" + lines)
        }
        XCTAssertFalse(text.contains("2026"))
    }

    func testWithoutReprintsAResizeRedrawsNothing() {
        var tmux = redrawingServer("", lines: 30)
        _ = tmux.answer("refresh-client -C 100x30")
        XCTAssertTrue(tmux.redrawAfterResize().isEmpty)
    }

    func testASyncBlockHoldsTheWholeReprint() {
        let tmux = redrawingServer("sync_block=3000", lines: 100)
        let reprint = tmux.reprint(of: [4])
        // 60 parts 50 ms apart, then the block's end a whole 3 s after its start.
        XCTAssertEqual(reprint.count, 61)
        XCTAssertEqual(reprint.dropFirst().map(\.0).reduce(.zero, +), .seconds(3))
        XCTAssertTrue(reprint[0].1.hasPrefix("%output %4 \\033[?2026h\\033[2J\\033[3J\\033[H"), reprint[0].1)
        XCTAssertEqual(reprint.last?.1, "%output %4 \\033[?2026l\n")
        let data = output(reprint.map(\.1).joined(), of: 4)
        XCTAssertEqual(data.components(separatedBy: "2026h").count, 2)
        XCTAssertEqual(data.components(separatedBy: "2026l").count, 2)
        XCTAssertTrue(data.hasSuffix("pane 4 line 100\\015\\012\\033[?2026l"))
    }

    func testAClearReprintsTheLinesTheBusyPaneStreamed() {
        var tmux = redrawingServer("clear_3j_after=4", lines: 3)
        XCTAssertEqual(tmux.busyPane, 0)
        XCTAssertEqual(tmux.streamLine(), "%output %0 \\015\\033[2Kpane 0 line 4\\015\\012\n")
        _ = tmux.streamLine()
        XCTAssertEqual(tmux.lineCount(of: 0), 5)
        XCTAssertEqual(tmux.lineCount(of: 1), 3)
        let data = output(tmux.reprint(of: [tmux.busyPane]).map(\.1).joined(), of: 0)
        XCTAssertEqual(data, "\\033[2J\\033[3J\\033[H" + (1...5).map { "pane 0 line \($0)\\015\\012" }.joined())
    }

    func testTheSpinnerRedrawsItsRowWithoutMovingDown() {
        let tmux = redrawingServer("spinner_fps=12")
        XCTAssertEqual(tmux.spinnerFrame(0), "%output %0 \\015\\033[2K⠋ Working 0\n")
        XCTAssertEqual(tmux.spinnerFrame(11), "%output %0 \\015\\033[2K⠙ Working 11\n")
    }

    /// `spinner_sync` draws each spinner frame inside its own synchronized update, as Claude Code does.
    func testASynchronizedSpinnerWrapsEachFrame() {
        let tmux = redrawingServer("spinner_fps=12,spinner_sync")
        XCTAssertTrue(tmux.redraw.spinnerSync)
        XCTAssertEqual(tmux.spinnerFrame(0), "%output %0 \\033[?2026h\\015\\033[2K⠋ Working 0\\033[?2026l\n")
        XCTAssertFalse(redrawingServer("spinner_fps=12").redraw.spinnerSync)
    }

    func testAStraddlingRegionErasesUpOneRowFewerThanItHas() {
        let tmux = redrawingServer("straddle_live=34")
        let first = tmux.straddleFrame(0)
        XCTAssertTrue(first.hasPrefix("%output %0 pane 0 live 0 row 1\\015\\012"), first)
        XCTAssertFalse(first.contains("\\033["))
        let next = tmux.straddleFrame(1)
        let erase = String(repeating: "\\033[2K\\033[1A", count: 33) + "\\033[2K\\033[G"
        XCTAssertTrue(next.hasPrefix("%output %0 " + erase + "pane 0 live 1 row 1\\015\\012"), next)
        XCTAssertEqual(next.components(separatedBy: "\\033[1A").count - 1, 33)
        XCTAssertTrue(next.hasSuffix("pane 0 live 1 row 34\n"), next)
    }

    func testTheAlternateScreenIsFilledAndReportedInListPanes() {
        var tmux = redrawingServer("alternate_after=5")
        _ = tmux.answer("refresh-client -C 30x4")
        _ = tmux.answer("select-window -t @1")
        let entry = tmux.enterAlternateScreen()
        let screen = "\\033[H\\033[2J" + (1...4).map { "\\033[\($0);1Hpane 4 alternate row \($0)" }.joined()
        XCTAssertEqual(entry, "%output %4 \\033[?1049h" + screen + "\n")
        XCTAssertTrue(tmux.answer("list-panes -t @1").contains("%4;30;4;0;3;1;;;;1;"))
        XCTAssertTrue(tmux.answer("list-panes -t @0").contains("%0;14;4;0;0;1;;;;0;"))
        // A resize has it fill the screen again at the new size, and reprint nothing.
        _ = tmux.answer("refresh-client -C 20x2")
        let redraw = tmux.redrawAfterResize()
        XCTAssertEqual(redraw.map(\.0), [.milliseconds(150)])
        XCTAssertEqual(redraw.first?.1, "%output %4 \\033[H\\033[2J\\033[1;1Hpane 4 alternate row\\033[2;1Hpane 4 alternate row\n")
    }

    /// The app's alternate screen query gets each of a window's panes with its `alternate_on` flag.
    func testTheAlternateScreenQueryAnswersEachPanesFlag() {
        var tmux = redrawingServer("alternate_after=5")
        _ = tmux.answer("select-window -t @1")
        let before = tmux.answer(TmuxAlternateScreenMonitor.command(windowID: 1))
        XCTAssertTrue(before.contains("\n%4 0\n%end"), before)
        _ = tmux.enterAlternateScreen()
        let after = tmux.answer(TmuxAlternateScreenMonitor.command(windowID: 1))
        XCTAssertTrue(after.contains("\n%4 1\n%end"), after)
        XCTAssertEqual(TmuxAlternateScreenMonitor.parse(String(after.split(separator: "\n")[1]) + "\n"), [4: true])
        let other = tmux.answer(TmuxAlternateScreenMonitor.command(windowID: 0))
        XCTAssertTrue(other.contains("\n%0 0\n"), other)
        XCTAssertFalse(other.contains("%4"), other)
    }

    /// The busy pane leaves its alternate screen as vim quits: the switch back and the prompt's row redrawn, then
    /// `list-panes` and the alternate screen query report the primary screen, and a resize reprints no full screen.
    func testLeavingTheAlternateScreenSwitchesBackAndReportsThePrimaryScreen() {
        var tmux = redrawingServer("alternate_after=2,alternate_exit_after=9")
        XCTAssertEqual(tmux.redraw.alternateExitAfter, .seconds(9))
        _ = tmux.answer("refresh-client -C 30x4")
        _ = tmux.answer("select-window -t @1")
        XCTAssertEqual(tmux.leaveAlternateScreen(), "", "a pane on its primary screen left nothing")
        _ = tmux.enterAlternateScreen()
        XCTAssertEqual(tmux.leaveAlternateScreen(), "%output %4 \\033[?1049l\\015\\033[2K\n")
        XCTAssertTrue(tmux.answer("list-panes -t @1").contains("%4;30;4;0;0;1;;;;0;"))
        XCTAssertTrue(tmux.answer(TmuxAlternateScreenMonitor.command(windowID: 1)).contains("\n%4 0\n%end"))
        _ = tmux.answer("refresh-client -C 20x2")
        XCTAssertEqual(tmux.redrawAfterResize().map(\.1), [])
    }

    func testAWiderClientWidensEveryWindowAndHoldsItsWidth() {
        var tmux = redrawingServer("wide_client_after=6")
        _ = tmux.answer("refresh-client -C 60x30")
        let wide = tmux.attachWideClient()
        let single = SimulatedTmuxServer.checksum("120x30,0,0,4") + ",120x30,0,0,4"
        XCTAssertTrue(wide.contains("%layout-change @1 \(single) \(single) \n"), wide)
        XCTAssertEqual(wide.components(separatedBy: "%layout-change").count - 1, 2)
        XCTAssertEqual(tmux.resizes, 2)
        // This client's own size changes the rows, but the windows stay as wide as the other client.
        XCTAssertTrue(tmux.answer("refresh-client -C 60x20").contains("%layout-change @1 " + SimulatedTmuxServer.checksum("120x20,0,0,4")))
        XCTAssertEqual(tmux.columns, 120)
        XCTAssertEqual(tmux.rows, 20)
    }

    /// Off the main actor, so the host app's launch can't delay the body. XCTest can still take a second or two
    /// after the body before the test ends, while the main thread is busy; that wait is outside the deadline.
    func testTheTransportReprintsAfterTheClientResizesWhileTheSpinnerTurns() async throws {
        var tmux = redrawingServer("reprint_on_resize,spinner_fps=200", reprintMilliseconds: 10)
        // Every wait a tenth or less of the default, so the whole exchange takes tens of milliseconds.
        tmux.redraw.redrawDelay = .milliseconds(15)
        tmux.redraw.reprintFrame = .milliseconds(5)
        _ = tmux.answer("kill-window -t @0")
        let transport = SimulatedTmuxControlTransport(server: tmux)
        try await transport.start(initialViewport: nil)
        try await transport.send(Data("refresh-client -C 100x30\n".utf8))
        // Closing the transport ends its stream, so the loop below ends even if the output stops.
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            await transport.close(disposition: .invalidated)
        }
        let clear = "%output %4 \\033[2J\\033[3J\\033[H"
        var received = ""
        for try await data in transport.receivedBytes {
            received += String(decoding: data, as: UTF8.self)
            // The spinner turns again once the reprint is done.
            if let reprint = received.range(of: clear), received[reprint.upperBound...].contains(" Working ") { break }
        }
        timeout.cancel()
        await transport.close(disposition: .invalidated)
        XCTAssertTrue(received.contains("%layout-change @1 "), received)
        let reprint = try XCTUnwrap(received.range(of: clear), received)
        XCTAssertTrue(received[..<reprint.lowerBound].contains("%output %4 \\015\\033[2K⠋ Working 0\n"), received)
        XCTAssertTrue(received[reprint.upperBound...].contains(" Working "), received)
    }

    /// `VOICEMUX_UI_TEST_TMUX_OPTIONS` seeds the server's `@voicemux-*` options, which `show-options -g` lists
    /// the way tmux does and the app reads back; the revision the app polls never changes.
    func testSeededOptionsAnswerShowOptionsAndAStableRevision() throws {
        var tmux = try XCTUnwrap(SimulatedTmuxServer(environment: [
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": #"{"@voicemux-theme":"latte","@voicemux-font":"Fira \"Code\""}"#,
        ]), "options alone make a server of one window")
        XCTAssertEqual(tmux.windows.map(\.panes), [[0]])

        // The reply block's own lines aren't options, so the whole answer parses as its body would.
        XCTAssertEqual(
            TmuxOptionLineParser.voiceMuxOptions(fromShowOptionsReply: tmux.answer(TmuxConfigMonitor.readCommand)),
            ["@voicemux-theme": "latte", "@voicemux-font": "Fira \"Code\""]
        )
        let revision = tmux.answer(TmuxConfigMonitor.revisionCommand)
        XCTAssertTrue(revision.contains("\n1\n%end"), revision)
        XCTAssertEqual(tmux.answer(TmuxConfigMonitor.revisionCommand).components(separatedBy: "\n")[1], "1")
    }

    /// The bytes a `send-keys -H` carries for a pane, which the received-input probe shows; other commands carry
    /// none.
    func testSendKeysHexIsTheInputAPaneReceives() {
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: "send-keys -H -t %0 68 69"), Data("hi".utf8))
        XCTAssertEqual(SimulatedTmuxServer.sentInput(in: "send-keys -H -t %3 0d"), Data([0x0D]))
        XCTAssertNil(SimulatedTmuxServer.sentInput(in: "select-pane -t %0"))
        XCTAssertNil(SimulatedTmuxServer.sentInput(in: "send-keys -t %1 'make test' Enter"))
    }

    func testReceivedInputEscapesControlCharacters() {
        XCTAssertEqual(SimulatedTmuxInputProbe.describe(Data("hi\r".utf8)), #"hi\r"#)
        XCTAssertEqual(SimulatedTmuxInputProbe.describe(Data([0x1B, 0x61, 0x0A, 0x01])), #"\ea\n\x01"#)
    }

    /// A recapture's pane state names `#{pane_current_command}` among its fields; it gets the whole pane record, which
    /// GhosttyKit's client needs or it ends the session, while the shell history's question gets the command alone.
    @MainActor func testARecaptureGetsThePaneRecordAndTheHistoryQuestionTheCommand() {
        var tmux = server()
        tmux.paneCommands = [4: "vim"]
        let recapture = tmux.answer(String(TmuxControllerTestCase.paneRecapture(0).dropLast()))
        let state = recapture.split(separator: "\n")[1]
        XCTAssertTrue(state.hasPrefix("%0;41;44;"), String(state))
        XCTAssertTrue(state.hasSuffix(";zsh;/home/demo"), String(state))

        XCTAssertTrue(tmux.answer("display-message -p -t %0 '#{pane_current_command}'").contains("\nzsh\n%end"))
        XCTAssertTrue(tmux.answer("display-message -p -t %4 '#{pane_current_command}'").contains("\nvim\n"))
    }

    // MARK: Client pauses

    /// With `client_pause` (or `recapture_delay`) the server is tmux 3.4, which pauses a pane for the client's
    /// recapture: `%pause` inside the pause's reply, `%continue` inside the continue's, and the pane paused between,
    /// which a capture doesn't end. Without it the server stays tmux 3.1, which can't pause a pane.
    func testAClientPauseHoldsThePaneUntilItsContinue() {
        var plain = server()
        XCTAssertTrue(plain.answer("display-message -p '#{version}'").contains("\n3.1\n"))

        var tmux = redrawingServer("client_pause")
        XCTAssertTrue(tmux.answer("display-message -p '#{version}'").contains("\n3.4\n"))
        let pause = tmux.answer("refresh-client -A '%1:pause'")
        XCTAssertTrue(pause.hasPrefix("%begin ") && pause.contains(" 1\n%pause %1\n%end "), pause)
        XCTAssertEqual(tmux.clientPausedPanes, [1])
        _ = tmux.answer("capture-pane -p -t %1")
        XCTAssertEqual(tmux.clientPausedPanes, [1], "a capture ended the pause")
        let resume = tmux.answer("refresh-client -A '%1:continue'")
        XCTAssertTrue(resume.hasPrefix("%begin ") && resume.contains(" 1\n%continue %1\n%end "), resume)
        XCTAssertEqual(tmux.clientPausedPanes, [])

        let slow = redrawingServer("recapture_delay=750")
        XCTAssertEqual(slow.redraw.recaptureDelay, .milliseconds(750))
        XCTAssertTrue(slow.redraw.pausesForRecaptures)
        XCTAssertFalse(server().redraw.pausesForRecaptures)
    }

    /// While the client has a pane paused, the transport drops every `%output` of it, as tmux does, while other panes'
    /// goes on; `recapture_delay` holds the reply to the paused pane's capture, and every reply after it, that long.
    func testAPausedPanesOutputIsDroppedAndItsCaptureComesLate() async throws {
        var tmux = redrawingServer("recapture_delay=400")
        tmux.echoesInput = true
        let transport = SimulatedTmuxControlTransport(server: tmux)
        try await transport.start(initialViewport: nil)
        let read = Task {
            var text = ""
            var continuedAt: ContinuousClock.Instant?
            for try await data in transport.receivedBytes {
                text += String(decoding: data, as: UTF8.self)
                if continuedAt == nil, text.contains("%continue %1") { continuedAt = .now }
                if text.contains("%output %1 c") { break }
            }
            return (text, continuedAt)
        }
        try await transport.send(Data("refresh-client -A '%1:pause'\n".utf8))
        try await transport.send(Data("send-keys -H -t %1 61\n".utf8))
        try await transport.send(Data("send-keys -H -t %0 62\n".utf8))
        let captured = ContinuousClock.now
        try await transport.send(Data("capture-pane -p -t %1 ; refresh-client -A '%1:continue'\n".utf8))
        try await transport.send(Data("send-keys -H -t %1 63\n".utf8))
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            await transport.close(disposition: .invalidated)
        }
        let (text, continuedAt) = try await read.value
        timeout.cancel()
        await transport.close(disposition: .invalidated)

        XCTAssertFalse(text.contains("%output %1 a"), "the paused pane's output came: \(text)")
        XCTAssertTrue(text.contains("%output %0 b"), "another pane's output was dropped: \(text)")
        let order = ["%pause %1", "%output %0 b", "%continue %1", "%output %1 c"].map { text.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.compactMap { $0 }, order.compactMap { $0 }.sorted(), text)
        XCTAssertFalse(order.contains(nil), text)
        let delay = try XCTUnwrap(continuedAt) - captured
        XCTAssertGreaterThanOrEqual(delay, .milliseconds(400), "the capture came early")
    }

    /// Ink redraws its box for the width a zoom gives its pane while the client has it paused: the redraw never
    /// comes as `%output`, and the capture after it reads the box at the new width.
    func testInksRedrawWhilePausedComesOnlyInTheCapture() async throws {
        let tmux = redrawingServer("ink_box=100,recapture_delay=300")
        let full = tmux.columns
        let transport = SimulatedTmuxControlTransport(server: tmux)
        try await transport.start(initialViewport: nil)
        let wide = "╭" + String(repeating: "─", count: full - 2) + "╮"
        let read = Task {
            var text = ""
            var sent = false
            for try await data in transport.receivedBytes {
                text += String(decoding: data, as: UTF8.self)
                if !sent, text.contains("%output %1 ") {
                    // Ink has drawn at the split width; the client pauses the pane, zooms it and recaptures it.
                    sent = true
                    text += "<<switch>>"
                    try await transport.send(Data("refresh-client -A '%1:pause' ; resize-pane -Z -t %1\n".utf8))
                    try await transport.send(Data("capture-pane -p -e -t %1 ; refresh-client -A '%1:continue'\n".utf8))
                }
                if text.contains("%continue %1") { break }
            }
            return text
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            await transport.close(disposition: .invalidated)
        }
        let text = try await read.value
        timeout.cancel()
        await transport.close(disposition: .invalidated)

        let after = try XCTUnwrap(text.components(separatedBy: "<<switch>>").last)
        XCTAssertFalse(after.contains("%output %1 "), "Ink's redraw came as output: \(after)")
        XCTAssertTrue(after.contains("\n" + wide + "\n"), "the capture isn't at the zoomed width: \(after)")
    }
}
