import Foundation
import XCTest

@testable import VoiceMux

@MainActor
final class TmuxSessionControllerCommandRunnerTests: TmuxControllerTestCase {
    func testRunWritesCommandAndReturnsBody() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.run("list-sessions -F '#{session_name}'") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["list-sessions -F '#{session_name}'\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "init\nlogs\n").utf8))
        let body = try await withTimeout { try await reply.value }
        XCTAssertEqual(body, "init\nlogs")
    }

    func testPaneCurrentCommandAsksForThePanesForegroundProgram() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.paneCurrentCommand(for: 1) }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["display-message -p -t %1 '#{pane_current_command}'\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "zsh\n").utf8))
        let program = try await withTimeout { try await reply.value }
        XCTAssertEqual(program, "zsh")
    }

    func testWindowNamesWithControlCharactersAreRefusedUnsent() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        XCTAssertFalse(h.controller.requestNewWindow(name: "a\nkill-server"))
        XCTAssertFalse(h.controller.requestNewWindow(name: ""))
        XCTAssertFalse(h.controller.requestRenameWindow(windowID: 0, name: "x\u{1B}"))
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)

        XCTAssertTrue(h.controller.requestRenameWindow(windowID: 0, name: "it's #(rm)"))
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [#"rename-window -t @0 -- 'it'\''s ##(rm)'"# + "\n"])
    }

    // MARK: Menu commands

    private func expectWrite(_ h: ReadyControllerHarness, _ expected: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [expected], file: file, line: line)
    }

    func testJoinPaneSendsTheSourceBesideTheTarget() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        h.controller.requestJoinPane(paneID: 1, besidePaneID: 2)
        try await expectWrite(h, "join-pane -d -s %1 -t %2\n")
    }

    func testMoveWindowTargetsTheIndexInThisSession() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        h.controller.requestMoveWindow(windowID: 0, toIndex: 7)
        try await expectWrite(h, "move-window -d -s @0 -t :7\n")
    }

    /// tmux's client stays on a window number: a swap that moves the shown window away selects it again, so the
    /// client stays on the window the app shows.
    func testSwappingTheShownWindowSelectsItAgain() async throws {
        let h = try await readyController(listWindowsBody: Self.threeWindows, expectedPaneCount: 3)
        h.controller.requestSwapWindows(windowID: 3, with: 0)
        try await expectWrite(h, "swap-window -s @3 -t @0 ; select-window -t @0\n")
        h.controller.requestSwapWindows(windowID: 0, with: 4)
        try await expectWrite(h, "swap-window -s @0 -t @4 ; select-window -t @0\n")
    }

    /// Without `-d` a swap of two windows off screen leaves the client's window number, and so the screen, alone.
    func testSwappingTwoBackgroundWindowsSelectsNothing() async throws {
        let h = try await readyController(listWindowsBody: Self.threeWindows, expectedPaneCount: 3)
        h.controller.requestSwapWindows(windowID: 3, with: 4)
        try await expectWrite(h, "swap-window -s @3 -t @4\n")
    }

    private static let threeWindows =
        windowRecord(id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", visibleLayout: "b7dd,83x44,0,0,0", name: "window-0")
        + windowRecord(id: 3, active: false, paneID: 3, layout: "b7e0,83x44,0,0,3", visibleLayout: "b7e0,83x44,0,0,3", name: "logs")
        + windowRecord(id: 4, active: false, paneID: 4, layout: "b7e1,83x44,0,0,4", visibleLayout: "b7e1,83x44,0,0,4", name: "build")

    func testSelectLayoutSendsEachPresetsTmuxName() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        for preset in TmuxSessionController.LayoutPreset.allCases {
            h.controller.requestSelectLayout(windowID: 0, layout: preset)
            try await expectWrite(h, "select-layout -t @0 \(preset.rawValue)\n")
        }
    }

    func testRenamePaneQuotesAndDoublesHashes() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        XCTAssertTrue(h.controller.requestRenamePane(paneID: 1, name: "it's #(rm)"))
        try await expectWrite(h, #"select-pane -t %1 -T 'it'\''s ##(rm)'"# + "\n")
        XCTAssertFalse(h.controller.requestRenamePane(paneID: 1, name: "x\u{1B}"))
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRenameSessionReadsBackTmuxsName() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.renameSession(to: "a.b") }
        try await expectWrite(h, "rename-session -- 'a.b'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "").utf8))
        try await expectWrite(h, "display-message -p '#{session_name}'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "a_b\n").utf8))
        let name = try await withTimeout { try await reply.value }
        XCTAssertEqual(name, "a_b")
    }

    /// GhosttyKit never reports a rename, so the controller's topology takes the new name itself: the title and the
    /// composer's drafts follow it while the session stays attached.
    func testRenameSessionPublishesTheTopologyUnderTheNewName() async throws {
        let topologies = RenameTopologyRecorder()
        let h = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3,
            callbacks: .init(onTopology: { topologies.append($0) })
        )
        XCTAssertEqual(topologies.latest?.sessionName, "main")
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.renameSession(to: "work") }
        try await expectWrite(h, "rename-session -- 'work'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "").utf8))
        try await expectWrite(h, "display-message -p '#{session_name}'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "work\n").utf8))
        _ = try await withTimeout { try await reply.value }
        try await waitUntil("the topology kept the old name") { topologies.latest?.sessionName == "work" }
        XCTAssertEqual(topologies.latest?.panes.count, 3, "the rename changed more than the name")
    }

    /// Renames the ready session to `name`, tmux reading it back as asked, and waits for the renamed topology.
    private func rename(_ h: ReadyControllerHarness, to name: String, _ n: inout Int, topologies: RenameTopologyRecorder) async throws {
        let controller = h.controller
        let reply = Task { try await controller.renameSession(to: name) }
        try await expectWrite(h, "rename-session -- '\(name)'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "").utf8))
        try await expectWrite(h, "display-message -p '#{session_name}'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "\(name)\n").utf8))
        _ = try await withTimeout { try await reply.value }
        try await waitUntil("no renamed topology") { topologies.latest?.sessionName == name }
    }

    /// Answers every command the controller has written, `list-windows` with `windows`, the rest with empty replies,
    /// until it writes no more.
    private func answerEverything(_ h: ReadyControllerHarness, _ n: inout Int, windows: String, panes: String = "") async {
        for _ in 0..<10 {
            await drain(h.controller)
            let commands = h.recorder.takeStrings().joined()
                .split(separator: "\n").flatMap { $0.components(separatedBy: " ; ") }
            guard !commands.isEmpty else { return }
            let replies = commands.map { command in
                if command.hasPrefix("list-windows -F '#{session_id}") { return responseBlock(commandNumber: &n, body: windows) }
                if command.hasPrefix("list-panes -s -F") { return responseBlock(commandNumber: &n, body: panes) }
                return responseBlock(commandNumber: &n, body: "")
            }
            h.controller.pump(Data(replies.joined().utf8))
        }
    }

    private static let renamedWindow = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", visibleLayout: "b7dd,83x44,0,0,0", name: "editor"
    )

    /// GhosttyKit goes on reporting the session's old name after a rename: each later topology of the same session
    /// still comes out under the new one, so a window change doesn't send the title and the drafts back.
    func testALaterTopologyOfTheRenamedSessionKeepsTheNewName() async throws {
        let topologies = RenameTopologyRecorder()
        let h = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3,
            callbacks: .init(onTopology: { topologies.append($0) })
        )
        var n = h.nextCommandNumber
        try await rename(h, to: "work", &n, topologies: topologies)

        h.controller.pump(Data("%window-renamed @0 editor\n".utf8))
        await answerEverything(h, &n, windows: Self.renamedWindow)
        try await waitUntil("no topology after the window change") { topologies.latest?.windows.first?.name == "editor" }
        XCTAssertEqual(topologies.latest?.sessionName, "work", "a later topology went back to the old name")
    }

    /// Once GhosttyKit reports another name for the session, that name stands: the rename no longer applies.
    func testTheRenameStopsOnceTmuxReportsAnotherName() async throws {
        let topologies = RenameTopologyRecorder()
        let h = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3,
            callbacks: .init(onTopology: { topologies.append($0) })
        )
        var n = h.nextCommandNumber
        try await rename(h, to: "work", &n, topologies: topologies)

        h.controller.pump(Data("%session-changed $42 later\n".utf8))
        await answerEverything(h, &n, windows: Self.threePaneZoomedWindow)
        try await waitUntil("the session's new name never came") { topologies.latest?.sessionName == "later" }
        h.controller.pump(Data("%window-renamed @0 editor\n".utf8))
        await answerEverything(h, &n, windows: Self.renamedWindow)
        try await waitUntil("no topology after the window change") { topologies.latest?.windows.first?.name == "editor" }
        XCTAssertEqual(topologies.latest?.sessionName, "later", "the old rename came back")
    }

    /// Another session that happens to have the renamed session's old name keeps it: it shares none of its windows.
    func testAnotherSessionWithTheOldNameIsntRelabelled() async throws {
        let topologies = RenameTopologyRecorder()
        let h = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3,
            callbacks: .init(onTopology: { topologies.append($0) })
        )
        var n = h.nextCommandNumber
        try await rename(h, to: "work", &n, topologies: topologies)

        let layout = SimulatedTmuxServer.checksum("83x44,0,0,9") + ",83x44,0,0,9"
        let otherSession = "$43 @7 1 %9 83 44 \(layout) \(layout) shell\n"
        h.controller.pump(Data("%session-changed $43 main\n".utf8))
        // The new session's one pane, with every field GhosttyKit's pane scan asks for.
        let pane = "%9;83;44;0;0;1;;;;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;0;0;43;8,16;zsh;/home/demo\n"
        await answerEverything(h, &n, windows: otherSession, panes: pane)
        try await waitUntil("the other session's topology never came") {
            topologies.latest?.windows.map(\.id.rawValue) == [7]
        }
        XCTAssertEqual(topologies.latest?.sessionName, "main", "another session took the renamed one's name")
    }

    /// The rename went through, so a read-back that fails still saves it: under the name asked for, as tmux keeps it.
    func testRenameSessionFallsBackToTheNameAskedForWhenTheReadBackFails() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.renameSession(to: "a.b:c") }
        try await expectWrite(h, "rename-session -- 'a.b:c'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "").utf8))
        try await expectWrite(h, "display-message -p '#{session_name}'\n")
        h.controller.pump(Data(errorBlock(commandNumber: &n, body: "no current client").utf8))
        let name = try await withTimeout { try await reply.value }
        XCTAssertEqual(name, "a_b_c")
    }

    /// Close kills the session by its id, which a rename leaves as it was, not by a name that may be stale.
    func testKillCurrentSessionKillsByTheSessionsID() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.killCurrentSession() }
        try await expectWrite(h, "display-message -p '#{session_id}'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "$42\n").utf8))
        try await expectWrite(h, "kill-session -t '$42'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "").utf8))
        try await withTimeout { try await reply.value }
    }

    func testRenameSessionRefusesControlCharactersUnsent() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let controller = h.controller
        for name in ["x\ny", ""] {
            await XCTAssertThrowsErrorAsync(try await controller.renameSession(to: name)) {
                XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
            }
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testOtherClientNamesKeepsOnlyThisSessionsOthers() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.otherClientNames() }
        try await expectWrite(h, "display-message -p '#{client_name}\t#{session_id}'\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "/dev/pts/0\t$1\n").utf8))
        try await expectWrite(h, "list-clients -F '#{client_name}\t#{session_id}'\n")
        h.controller.pump(Data(responseBlock(
            commandNumber: &n, body: "/dev/pts/0\t$1\n/dev/pts/3\t$1\n/dev/pts/4\t$2\n"
        ).utf8))
        let names = try await withTimeout { try await reply.value }
        XCTAssertEqual(names, ["/dev/pts/3"])
    }

    func testDetachClientQuotesTheTarget() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.detachClient(named: "/dev/it's") }
        try await expectWrite(h, #"detach-client -t '/dev/it'\''s'"# + "\n")
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "").utf8))
        try await withTimeout { try await reply.value }
    }

    /// tmux reads its flags after taking the quotes away, so a name starting with `-` would be a flag
    /// ("unknown flag -x" from tmux 3.6a) without `--` before it.
    func testRenameToANameStartingWithADashEndsTheFlags() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        XCTAssertTrue(h.controller.requestRenameWindow(windowID: 0, name: "-x"))
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["rename-window -t @0 -- '-x'\n"])
    }

    /// tmux 3.6a's own layout after splitting the active pane until no room is left: ten panes nested eight deep,
    /// down to 1x1 cells. Every pane is hydrated.
    func testHydratesEveryPaneOfADeeplyNestedLayoutFromTmux() async throws {
        let layout = "ea37,83x44,0,0[83x22,0,0,0,83x21,0,23{41x21,0,23,1,41x21,42,23[41x10,42,23,2,41x10,42,34"
            + "{20x10,42,34,3,20x10,63,34[20x5,63,34,4,20x4,63,40{10x4,63,40,5,9x4,74,40[9x2,74,40,6,9x1,74,43"
            + "{4x1,74,43,7,2x1,79,43,8,1x1,82,43,9}]}]}]}]"
        let record = Self.windowRecord(id: 0, active: true, paneID: 9, layout: layout, visibleLayout: layout, name: "deep")
        _ = try await readyController(listWindowsBody: record, expectedPaneCount: 10)
    }

    func testRunRejectsNewlines() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        await XCTAssertThrowsErrorAsync(try await h.controller.run("ls\nkill-server")) {
            XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
        }
        await XCTAssertThrowsErrorAsync(try await h.controller.run("ls\rkill-server")) {
            XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    /// tmux parses a blank or comment-only line to no command and sends no
    /// reply block, so such a request would take the next command's reply.
    func testRunRejectsBlankAndCommentOnlyCommands() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let controller = h.controller
        for command in ["", "   ", "\t", "# note", "  # x ; y", "#kill-server"] {
            await XCTAssertThrowsErrorAsync(try await withTimeout { try await controller.run(command) }) {
                XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand, command)
            }
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRunAllowsHashInsideACommand() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let command = "display-message -p '#{session_name}'"
        let reply = Task { try await h.controller.run(command) }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [command + "\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "main\n").utf8))
        let body = try await withTimeout { try await reply.value }
        XCTAssertEqual(body, "main")
    }

    func testRunSurfacesTmuxErrorBody() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.run("kill-session -t x") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        _ = h.recorder.takeStrings()
        h.controller.pump(Data(errorBlock(commandNumber: &n, body: "can't find session: x").utf8))
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await reply.value }) {
            XCTAssertEqual($0 as? TmuxCommandError, .commandFailed("can't find session: x"))
        }
    }

    func testRunPassesQuotedArgumentsVerbatim() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let command = "send-keys -t %1 'echo \"$HOME\"' Enter"
        let reply = Task { try await h.controller.run(command) }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [command + "\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n).utf8))
        let body = try await withTimeout { try await reply.value }
        XCTAssertEqual(body, "")
    }

    func testConcurrentRunsResolveToTheirOwnReplies() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let first = Task { try await h.controller.run("display-message -p first") }
        try await waitUntil("first not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["display-message -p first\n"])
        let second = Task { try await h.controller.run("display-message -p second") }
        try await waitUntil("second not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["display-message -p second\n"])

        h.controller.pump(Data(
            (responseBlock(commandNumber: &n, body: "one\n")
                + responseBlock(commandNumber: &n, body: "two\n")).utf8
        ))
        let firstBody = try await withTimeout { try await first.value }
        let secondBody = try await withTimeout { try await second.value }
        XCTAssertEqual(firstBody, "one")
        XCTAssertEqual(secondBody, "two")
    }

    func testRunFailsOutstandingCommandsOnShutdown() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let reply = Task { try await h.controller.run("list-sessions") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        _ = h.recorder.takeStrings()

        await shutDown(h.controller)

        await XCTAssertThrowsErrorAsync(try await withTimeout { try await reply.value }) {
            XCTAssertEqual($0 as? TmuxCommandError, .sessionUnavailable)
        }
    }

    func testRunAfterShutdownFailsWithoutWriting() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        await shutDown(h.controller)
        let controller = h.controller
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await controller.run("list-sessions") }) {
            XCTAssertEqual($0 as? TmuxCommandError, .sessionUnavailable)
        }
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRunRejectsUnquotedSemicolon() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        for command in [
            "display-message -p a ; kill-pane -t %3",
            "display-message -p a; kill-pane -t %3",
            "display-message -p a;kill-pane",
            "display-message -p 'a' ; kill-pane",
            "display-message -p \"a\";kill-pane",
            "display-message -p \\\\; kill-pane",
        ] {
            let controller = h.controller
            await XCTAssertThrowsErrorAsync(try await withTimeout { try await controller.run(command) }) {
                XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand, command)
            }
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRunAllowsQuotedSemicolon() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        for command in [
            "display-message -p 'a;b'",
            "display-message -p \"a ; b\"",
            "display-message -p \"it's;\\\" ok\"",
        ] {
            let reply = Task { try await h.controller.run(command) }
            try await waitUntil("not written: \(command)") { h.recorder.hasWrites }
            XCTAssertEqual(h.recorder.takeStrings(), [command + "\n"])
            h.controller.pump(Data(responseBlock(commandNumber: &n, body: "ok\n").utf8))
            let body = try await withTimeout { try await reply.value }
            XCTAssertEqual(body, "ok")
        }
    }

    func testRunAllowsEscapedSemicolon() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let command = "send-keys -t %1 echo \\; Enter"
        let reply = Task { try await h.controller.run(command) }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [command + "\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n).utf8))
        let body = try await withTimeout { try await reply.value }
        XCTAssertEqual(body, "")
    }

    func testRunAfterTransportClosedFailsWithoutWriting() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        h.controller.transportClosed()
        await drain(h.controller)
        let controller = h.controller
        // A closed transport lost the connection; the session goes on in tmux.
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await controller.run("list-sessions") }) {
            XCTAssertEqual($0 as? TmuxCommandError, .connectionLost)
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRunMapsClientRejectedCommandToInvalidCommand() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let controller = h.controller
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await controller.run("") }) {
            XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testRunBeforeAttachIsSessionUnavailable() async throws {
        _ = try GhosttyKitRuntime()
        let recorder = ControllerOutboundRecorder()
        let controller = TmuxSessionController(callbacks: .init())
        addTeardownBlock { await withCheckedContinuation { c in controller.shutdown { c.resume() } } }
        controller.setOutboundSink { recorder.append($0) }
        try await withCheckedThrowingContinuation { continuation in
            controller.start(initialSize: .init(cols: 83, rows: 44)) { continuation.resume(with: $0) }
        }
        await drain(controller)
        _ = recorder.takeStrings()
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await controller.run("list-sessions") }) {
            XCTAssertEqual($0 as? TmuxCommandError, .sessionUnavailable)
        }
        await drain(controller)
        XCTAssertFalse(recorder.hasWrites)
    }

    func testCapturePaneWritesCommandAndReturnsTrimmedText() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.capturePane(1, lines: 20) }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["capture-pane -p -J -t %1 -S -20\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "$ ls\nfoo\n\n\n").utf8))
        let text = try await withTimeout { try await reply.value }
        XCTAssertEqual(text, TmuxPaneText(paneID: 1, text: "$ ls\nfoo", truncated: false))
    }

    func testCapturePaneRejectsUnknownPane() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await h.controller.capturePane(99, lines: 10) }) {
            XCTAssertEqual($0 as? TmuxCommandError, .paneUnavailable)
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    /// The `=` makes tmux match the name exactly, not as a prefix or glob.
    func testKillSessionQuotesNameAsAnExactTarget() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.killSession(named: "my session") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["kill-session -t '=my session'\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n).utf8))
        try await withTimeout { try await reply.value }
    }

    /// A session called "it's" is killed, not refused: tmux 3.6a kills it from `'=it'\''s'`, and the `=` keeps
    /// it from killing "it's-longer" too.
    func testKillSessionQuotesANameWithAQuote() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.killSession(named: "it's") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), [#"kill-session -t '=it'\''s'"# + "\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n).utf8))
        try await withTimeout { try await reply.value }

        // A `;` inside the quotes is part of the name, not a second command.
        let semicolon = Task { try await h.controller.killSession(named: "a;b") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["kill-session -t '=a;b'\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n).utf8))
        try await withTimeout { try await semicolon.value }
    }

    func testKillSessionRejectsUnquotableNames() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        for name in ["a\nb", ""] {
            await XCTAssertThrowsErrorAsync(try await h.controller.killSession(named: name)) {
                XCTAssertEqual($0 as? TmuxCommandError, .invalidCommand)
            }
        }
        await drain(h.controller)
        XCTAssertFalse(h.recorder.hasWrites)
    }

    func testWindowIndexesParsesListWindowsReply() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.windowIndexes() }
        try await waitUntil("not written") { h.recorder.hasWrites }
        XCTAssertEqual(h.recorder.takeStrings(), ["list-windows -F '#{window_id} #{window_index}'\n"])
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "@0 1\n@3 2\nbogus\n").utf8))
        let indexes = try await withTimeout { try await reply.value }
        XCTAssertEqual(indexes, [0: 1, 3: 2])
    }

    func testWindowIndexesSkipsMalformedLinesAndToleratesWhitespace() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        var n = h.nextCommandNumber
        let reply = Task { try await h.controller.windowIndexes() }
        try await waitUntil("not written") { h.recorder.hasWrites }
        _ = h.recorder.takeStrings()
        h.controller.pump(Data(responseBlock(commandNumber: &n, body: "@1  2\n@4 3\r\n@x 1\n").utf8))
        let indexes = try await withTimeout { try await reply.value }
        XCTAssertEqual(indexes, [1: 2, 4: 3])
    }

    func testKillSessionFailsWithSessionUnavailableWhenExitArrivesFirst() async throws {
        let h = try await readyController(listWindowsBody: Self.threePaneZoomedWindow, expectedPaneCount: 3)
        let reply = Task { try await h.controller.killSession(named: "mine") }
        try await waitUntil("not written") { h.recorder.hasWrites }
        _ = h.recorder.takeStrings()
        h.controller.pump(Data("%exit\n".utf8))
        await XCTAssertThrowsErrorAsync(try await withTimeout { try await reply.value }) {
            XCTAssertEqual($0 as? TmuxCommandError, .sessionUnavailable)
        }
    }
}

@MainActor
private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ verify: (Error) -> Void
) async {
    do {
        _ = try await expression()
        XCTFail("expected error", file: file, line: line)
    } catch {
        verify(error)
    }
}

private final class RenameTopologyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [TmuxSessionController.TopologySnapshot] = []

    func append(_ snapshot: TmuxSessionController.TopologySnapshot) {
        lock.withLock { snapshots.append(snapshot) }
    }

    var latest: TmuxSessionController.TopologySnapshot? {
        lock.withLock { snapshots.last }
    }

    var all: [TmuxSessionController.TopologySnapshot] {
        lock.withLock { snapshots }
    }
}
