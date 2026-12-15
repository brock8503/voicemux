import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

@MainActor
final class TmuxTerminalScreenAdapterTests: XCTestCase {
    /// Close closes the terminal only once its session is gone: a kill tmux answered by closing this client counts;
    /// a refused one leaves the session, and its terminal, as they were.
    func testCloseSessionClosesTheTerminalOnlyOnceTheSessionIsGone() {
        XCTAssertTrue(TmuxTerminalScreenAdapter.sessionIsGone(after: TmuxCommandError.sessionUnavailable))
        XCTAssertFalse(TmuxTerminalScreenAdapter.sessionIsGone(after: TmuxCommandError.commandFailed("can't find session")))
        XCTAssertFalse(TmuxTerminalScreenAdapter.sessionIsGone(after: TmuxCommandError.connectionLost))
        XCTAssertFalse(TmuxTerminalScreenAdapter.sessionIsGone(after: TmuxCommandError.invalidCommand))
    }

    func testIdentityRegistryKeepsPaneRoundTripStable() {
        var registry = TmuxTerminalIdentityRegistry()
        let paneID = TmuxPaneID(41)

        let surfaceID = registry.surfaceID(for: paneID)

        XCTAssertEqual(registry.surfaceID(for: paneID), surfaceID)
        XCTAssertEqual(registry.paneID(for: surfaceID), paneID)
        XCTAssertNil(registry.paneID(for: UUID()))
    }

    func testIdentityRegistryKeepsWindowRoundTripStable() {
        var registry = TmuxTerminalIdentityRegistry()
        let windowID = TmuxWindowID(17)

        let surfaceID = registry.surfaceID(for: windowID)

        XCTAssertEqual(registry.surfaceID(for: windowID), surfaceID)
        XCTAssertEqual(registry.windowID(for: surfaceID), windowID)
        XCTAssertNil(registry.windowID(for: UUID()))
    }

    func testPendingPaneFocusWinsUntilTmuxConfirmsIt() {
        let activePaneIDs: Set<TmuxPaneID> = [10, 11]

        XCTAssertEqual(
            TmuxTerminalScreenAdapter.resolvedFocusedPaneID(
                server: 10,
                pending: 11,
                activePaneIDs: activePaneIDs
            ),
            11
        )
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.resolvedFocusedPaneID(
                server: 11,
                pending: nil,
                activePaneIDs: activePaneIDs
            ),
            11
        )
    }

    func testPendingPaneFocusCannotEscapeTheActiveWindow() {
        XCTAssertEqual(
            TmuxTerminalScreenAdapter.resolvedFocusedPaneID(
                server: 10,
                pending: 99,
                activePaneIDs: [10, 11]
            ),
            10
        )
    }

    /// Another client holds the window wider than this one while it is away: a reconnect's kept screen waits
    /// until the window is back at this client's width, and is told once it is.
    func testAWindowWiderThanThisClientIsWaitedForUntilItIsBack() throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.noteClientSizeSent(.init(cols: 50, rows: 83))
        session.handleTopology(fitTopology(windowWidth: 158))

        var fitted = 0
        XCTAssertEqual(session.whenFitted { fitted += 1 }, .wide)
        session.handleTopology(fitTopology(windowWidth: 158))
        XCTAssertEqual(fitted, 0, "told while the window was still wide")

        session.handleTopology(fitTopology(windowWidth: 50))
        XCTAssertEqual(fitted, 1)
        XCTAssertNil(session.whenFitted { fitted += 1 }, "a window back at this client's width fits at once")
        session.handleTopology(fitTopology(windowWidth: 50))
        XCTAssertEqual(fitted, 1, "told more than once")
    }

    /// A window at this client's width, or narrower, or before any size was sent, has nothing to wait for.
    func testAWindowNoWiderThanThisClientFitsAtOnce() throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.handleTopology(fitTopology(windowWidth: 158))
        XCTAssertNil(session.pendingFit, "no size sent yet")
        session.noteClientSizeSent(.init(cols: 50, rows: 83))
        session.handleTopology(fitTopology(windowWidth: 40))
        XCTAssertNil(session.whenFitted { XCTFail("called though it fit") })
    }

    /// A window is wide before anything else; at this client's width, a pane still holding its frame over its
    /// redraw is waited for.
    func testAScreenFitsOnceItIsAtThisClientsWidthAndDrawnThere() {
        XCTAssertEqual(TmuxScreenFit.pending(windowColumns: 158, clientColumns: 50, isRedrawing: false), .wide)
        XCTAssertEqual(TmuxScreenFit.pending(windowColumns: 158, clientColumns: 50, isRedrawing: true), .wide)
        XCTAssertEqual(TmuxScreenFit.pending(windowColumns: 50, clientColumns: 50, isRedrawing: true), .redrawing)
        XCTAssertNil(TmuxScreenFit.pending(windowColumns: 50, clientColumns: 50, isRedrawing: false))
        XCTAssertNil(TmuxScreenFit.pending(windowColumns: 158, clientColumns: nil, isRedrawing: false))
    }

    private func fitTopology(windowWidth: UInt32) -> TmuxSessionController.TopologySnapshot {
        TmuxSessionController.TopologySnapshot(
            sessionName: "fit",
            windows: [
                TmuxSessionController.WindowInfo(
                    id: 1, name: "claude", active: true, zoomed: false, width: windowWidth, height: 44,
                    activePaneID: 10
                )
            ],
            panes: [pane(id: 10, windowID: 1, width: windowWidth, height: 44)],
            activeWindowID: 1
        )
    }

    private func makeSession(runtime: GhosttyKitRuntime) -> TmuxTerminalSession {
        TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { _, _, _, _, completion in
                completion(.failure(.surfaceCreationFailed(
                    GHOSTTY_TERMINAL_SURFACE_RESULT_INVALID_INPUT
                )))
            }
        )
    }

    private func window(
        id: TmuxWindowID,
        active: Bool,
        paneID: TmuxPaneID?,
        name: String = "",
        zoomed: Bool = true
    ) -> TmuxSessionController.WindowInfo {
        TmuxSessionController.WindowInfo(
            id: id,
            name: name,
            active: active,
            zoomed: zoomed,
            width: 80,
            height: 24,
            activePaneID: paneID
        )
    }

    private func pane(
        id: TmuxPaneID,
        windowID: TmuxWindowID,
        x: UInt32 = 0,
        y: UInt32 = 0,
        width: UInt32 = 80,
        height: UInt32 = 24,
        currentCommand: String = "",
        currentPath: String = ""
    ) -> TmuxSessionController.PaneInfo {
        TmuxSessionController.PaneInfo(
            id: id,
            windowID: windowID,
            x: x,
            y: y,
            width: width,
            height: height, columns: width, rows: height,
            currentCommand: currentCommand,
            currentPath: currentPath,
            phase: .live
        )
    }

    private func topology(
        windowID: TmuxWindowID = 1,
        zoomed: Bool,
        activePaneID: TmuxPaneID? = 10,
        paneCount: Int
    ) -> TmuxSessionController.TopologySnapshot {
        TmuxSessionController.TopologySnapshot(
            sessionName: "zoom-default-test",
            windows: [window(
                id: windowID,
                active: true,
                paneID: activePaneID,
                zoomed: zoomed
            )],
            panes: (0..<paneCount).map { offset in
                pane(
                    id: TmuxPaneID(UInt64(10 + offset)),
                    windowID: windowID,
                    x: UInt32(offset * 40),
                    width: UInt32(paneCount == 1 ? 80 : 39)
                )
            },
            activeWindowID: windowID
        )
    }

    func testMultipaneZoomDefaultTargetsAnUnzoomedWindowOnlyOnce() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)
        let topology = topology(zoomed: false, paneCount: 2)

        XCTAssertEqual(policy.windowIDsNeedingChange(in: topology), [1])
        XCTAssertEqual(policy.windowIDsNeedingChange(in: topology), [])
    }

    func testMultipaneZoomDefaultUnzoomsAnAlreadyZoomedWindowWhenDisabled() {
        var policy = TmuxMultipaneZoomDefaultPolicy()

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: true, paneCount: 2)),
            [1]
        )
    }

    func testMultipaneZoomDefaultDoesNotToggleAMatchingWindow() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: true, paneCount: 2)),
            []
        )
    }

    func testChangingGlobalDefaultResetsAResolvedWindow() {
        var policy = TmuxMultipaneZoomDefaultPolicy()

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            []
        )
        XCTAssertTrue(policy.setEnabled(true))
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            [1]
        )
    }

    func testGlobalResetForwardsLatestIntentAgainstStaleMatchingTopology() {
        var policy = TmuxMultipaneZoomDefaultPolicy()
        let staleUnzoomedTopology = topology(zoomed: false, paneCount: 2)

        XCTAssertTrue(policy.setEnabled(true))
        XCTAssertEqual(
            policy.windowIDsNeedingChange(
                in: staleUnzoomedTopology,
                afterSettingChange: true
            ),
            [1]
        )

        XCTAssertTrue(policy.setEnabled(false))
        XCTAssertEqual(
            policy.windowIDsNeedingChange(
                in: staleUnzoomedTopology,
                zoomingWindowIDs: [1],
                afterSettingChange: true
            ),
            [1]
        )
    }

    func testGlobalChangeDoesNotSubmitAnAlreadyMatchingWindow() {
        var policy = TmuxMultipaneZoomDefaultPolicy()
        let topology = topology(zoomed: true, paneCount: 2)

        XCTAssertTrue(policy.setEnabled(true))
        XCTAssertEqual(policy.windowIDsNeedingChange(in: topology), [])
        XCTAssertEqual(policy.windowIDsNeedingChange(in: topology), [])
    }

    func testMultipaneZoomDefaultWaitsUntilASinglePaneWindowBecomesMultipane() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 1)),
            []
        )
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            [1]
        )
    }

    func testMultipaneZoomDefaultReappliesAfterReturningToOnePane() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            [1]
        )
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 1)),
            []
        )
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            [1]
        )
    }

    func testReturningToOnePaneEndsThePerWindowChoice() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)
        policy.recordWindowChoice(1)

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            []
        )
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 1)),
            []
        )
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            [1]
        )
    }

    func testMultipaneZoomDefaultWaitsForAnAuthoritativeActivePane() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)

        XCTAssertEqual(
            policy.windowIDsNeedingChange(
                in: topology(zoomed: false, activePaneID: nil, paneCount: 2)
            ),
            []
        )
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            [1]
        )
    }

    func testPerWindowResolutionLastsUntilGlobalDefaultChanges() {
        var policy = TmuxMultipaneZoomDefaultPolicy(isEnabled: true)
        policy.recordWindowChoice(1)

        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: false, paneCount: 2)),
            []
        )
        XCTAssertTrue(policy.setEnabled(false))
        XCTAssertEqual(
            policy.windowIDsNeedingChange(in: topology(zoomed: true, paneCount: 2)),
            [1]
        )
    }

    func testNormalMultipaneViewportProjectsEveryTmuxPaneRectangle() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )

        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "split-test",
            windows: [
                TmuxSessionController.WindowInfo(
                    id: 1,
                    name: "split",
                    active: true,
                    zoomed: false,
                    width: 80,
                    height: 24,
                    activePaneID: 11
                )
            ],
            panes: [
                pane(
                    id: 10,
                    windowID: 1,
                    width: 39,
                    currentCommand: "nvim",
                    currentPath: "/work/editor"
                ),
                pane(
                    id: 11,
                    windowID: 1,
                    x: 40,
                    width: 40,
                    currentCommand: "node",
                    currentPath: "/work/server"
                )
            ],
            activeWindowID: 1
        ))

        let viewport = adapter.terminalScreenPresentationProjection.viewport
        XCTAssertEqual(viewport.windowGrid, .init(columns: 80, rows: 24))
        XCTAssertFalse(viewport.isServerZoomed)
        XCTAssertEqual(viewport.panes.count, 2)
        XCTAssertEqual(
            viewport.panes.map(\.normalFrame),
            [
                .init(x: 0, y: 0, columns: 39, rows: 24),
                .init(x: 40, y: 0, columns: 40, rows: 24),
            ]
        )
        XCTAssertEqual(viewport.panes.map(\.visibleFrame), viewport.panes.map(\.normalFrame))
        XCTAssertEqual(viewport.panes.map(\.isFocused), [false, true])
        XCTAssertEqual(viewport.paneLines, [
            GhosttyPaneLine(orientation: .vertical, position: 39.5, start: -0.5, end: 24.5, ink: .separator, width: 1, cap: .butt),
        ], "the divider in tmux's border")
        XCTAssertEqual(
            viewport.paneOutline,
            GhosttyPaneOutline(left: 39.5, top: 0, right: 80, bottom: 24, windowEdges: [.top, .right, .bottom]),
            "an outline around the focused pane"
        )

        await session.shutdown()
    }

    /// The breadcrumb names the pane by tmux's `pane_title` without the navigation menu ever opening.
    func testBreadcrumbNamesThePaneByItsTmuxTitleOnceTopologyArrives() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        var replies = ["%10\t1\tclaude\tclaude-ui-polish\n", "%10\t1\tclaude\tclaude-renamed\n"]
        adapter.paneTitlesQuery = { command in
            XCTAssertEqual(command, TmuxTerminalScreenAdapter.paneTitlesCommand)
            return replies.isEmpty ? "" : replies.removeFirst()
        }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })

        func breadcrumbPane() -> String? {
            let windows = TerminalNavigationProjection.windows(adapter.windowSelectionSheetRenderProjection())
            let window = windows.first(where: \.isCurrent)
            let panes = window.map {
                TerminalNavigationProjection.panes(adapter.paneSelectionSheetRenderProjection(topLevelID: $0.id))
            } ?? []
            return TerminalLocationTitle.make(sessionName: "init", window: window, panes: panes, showsPane: true).pane
        }
        func settle() async { for _ in 0..<20 { await Task.yield() } }

        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm")],
            panes: [pane(id: 10, windowID: 1, currentCommand: "abduco")],
            activeWindowID: 1
        ))
        await settle()
        XCTAssertEqual(breadcrumbPane(), "claude-ui-polish")

        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm", zoomed: false)],
            panes: [pane(id: 10, windowID: 1, currentCommand: "abduco")],
            activeWindowID: 1
        ))
        await settle()
        XCTAssertEqual(breadcrumbPane(), "claude-renamed", "a later topology change picks up a new title")

        await session.shutdown()
    }

    /// The menu's numbers are tmux's own, and follow each newest reply.
    func testPaneIndexesFollowTheNewestReply() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        var replies = ["%10 1 0\t\tzsh\tone\n", "%10 3 1\t\tzsh\tone\n"]
        adapter.paneTitlesQuery = { _ in replies.isEmpty ? "" : replies.removeFirst() }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        func settle() async { for _ in 0..<20 { await Task.yield() } }
        func indexes() -> (window: Int?, pane: Int?) {
            let windows = adapter.windowSelectionSheetRenderProjection().windows
            let panes = windows.first.map { adapter.paneSelectionSheetRenderProjection(topLevelID: $0.id).panes } ?? []
            return (windows.first?.tmuxIndex, panes.first?.tmuxIndex)
        }
        let snapshot = TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm")],
            panes: [pane(id: 10, windowID: 1, currentCommand: "zsh")],
            activeWindowID: 1
        )
        session.handleTopology(snapshot)
        await settle()
        XCTAssertEqual(indexes().window, 1)
        XCTAssertEqual(indexes().pane, 0)
        session.handleTopology(snapshot)
        await settle()
        XCTAssertEqual(indexes().window, 3)
        XCTAssertEqual(indexes().pane, 1)

        await session.shutdown()
    }

    /// Windows and panes offer a rename, filled with the name the menu shows: the window's name, the pane's title.
    func testWindowsAndPanesOfferRename() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "%10 0 0\t\tzsh\tclaude-ui-polish\n" }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm")],
            panes: [pane(id: 10, windowID: 1, currentCommand: "zsh")],
            activeWindowID: 1
        ))
        for _ in 0..<20 { await Task.yield() }

        let window = try XCTUnwrap(adapter.windowSelectionSheetRenderProjection().windows.first)
        XCTAssertEqual(window.renameField, TerminalRenameField(name: "voiceterm", placeholder: "Window name"))
        let pane = try XCTUnwrap(adapter.paneSelectionSheetRenderProjection(topLevelID: window.id).panes.first)
        XCTAssertEqual(pane.renameField, TerminalRenameField(name: "claude-ui-polish", placeholder: "Pane name"))

        await session.shutdown()
    }

    /// A pane is renamed through tmux, and its title read again; a name tmux would refuse, or a pane gone, isn't sent.
    func testRenamingAPaneAsksTmuxAndRereadsTheTitles() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        var queries = 0
        adapter.paneTitlesQuery = { _ in
            queries += 1
            return "%10 0 0\t\tzsh\tzsh\n"
        }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm")],
            panes: [pane(id: 10, windowID: 1, currentCommand: "zsh")],
            activeWindowID: 1
        ))
        for _ in 0..<20 { await Task.yield() }
        let window = try XCTUnwrap(adapter.windowSelectionSheetRenderProjection().windows.first)
        let paneID = try XCTUnwrap(adapter.paneSelectionSheetRenderProjection(topLevelID: window.id).panes.first?.id)
        let before = queries

        XCTAssertTrue(adapter.renamePane(paneID, to: "logs"))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertGreaterThan(queries, before, "the titles weren't read again")
        XCTAssertFalse(adapter.renamePane(paneID, to: ""), "an empty name was sent")
        XCTAssertFalse(adapter.renamePane(paneID, to: "two\nlines"), "a newline was sent")
        XCTAssertFalse(adapter.renamePane(UUID(), to: "logs"), "a pane the adapter doesn't know was renamed")

        await session.shutdown()
    }

    /// At an attach the pane on screen is captured first: the current window's active pane, here the second
    /// window's second pane. GhosttyKit's viewer captured every pane in tmux's order, one command group tmux answers
    /// in turn, so the pane on screen waited behind every pane listed before it (70 to 306 ms on a phone).
    func testTheAttachCapturesThePaneOnScreenFirst() async throws {
        let runtime = try GhosttyKitRuntime()
        var tmux = SimulatedTmuxServer(windows: [
            .init(id: 0, index: 0, name: "shell", panes: [0]),
            .init(id: 1, index: 1, name: "work", panes: [1, 2]),
        ])
        _ = tmux.answer("select-window -t @1")
        _ = tmux.answer("select-pane -t %2")
        let transport = CommandRecordingTransport(SimulatedTmuxControlTransport(server: tmux))
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: transport,
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        session.connect(viewport: .default)
        func capturedPanes() -> [String] {
            var panes: [String] = []
            for line in transport.lines where line.hasPrefix("capture-pane ") {
                guard let pane = line.components(separatedBy: "-t %").last, !panes.contains(pane) else { continue }
                panes.append(pane)
            }
            return panes
        }
        let deadline = ContinuousClock.now + .seconds(10)
        while capturedPanes().count < 3, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(Set(capturedPanes()), ["0", "1", "2"], "not every pane was captured")
        XCTAssertEqual(capturedPanes().first, "2", "the pane on screen wasn't captured first: \(capturedPanes())")
        await session.shutdown()
        withExtendedLifetime(runtime) {}
    }

    /// Closing a background window's only pane closes the window, which leaves the menu's windows, as closing the
    /// window does: the simulated tmux tells both with `%window-close`, as tmux 3.8 does.
    func testClosingABackgroundWindowsOnlyPaneTakesTheWindowAway() async throws {
        for byPane in [true, false] {
            let runtime = try GhosttyKitRuntime()
            let tmux = SimulatedTmuxServer(windows: [
                .init(id: 0, index: 0, name: "shell", panes: [0]),
                .init(id: 1, index: 1, name: "logs", panes: [2]),
            ])
            let session = TmuxTerminalSession(
                app: runtime.appHandleForTesting,
                transport: SimulatedTmuxControlTransport(server: tmux),
                baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
                paneViewTheme: { .voicemuxDark }
            )
            let adapter = TmuxTerminalScreenAdapter()
            adapter.paneTitlesQuery = { _ in "" }
            adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
            session.connect(viewport: .default)
            let windows = { adapter.windowSelectionSheetRenderProjection().windows }
            let attached = ContinuousClock.now + .seconds(10)
            while windows().count < 2, ContinuousClock.now < attached {
                try await Task.sleep(for: .milliseconds(20))
            }
            let logs = try XCTUnwrap(windows().last, "byPane=\(byPane)")
            if byPane {
                let pane = try XCTUnwrap(adapter.paneSelectionSheetRenderProjection(topLevelID: logs.id).panes.first?.id)
                XCTAssertEqual(adapter.closePane(pane), .queued)
            } else {
                XCTAssertEqual(adapter.closeTopLevel(logs.id), .queued)
            }
            let closed = ContinuousClock.now + .seconds(5)
            while windows().count > 1, ContinuousClock.now < closed {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(windows().count, 1, "byPane=\(byPane)")
            XCTAssertFalse(windows().contains { $0.id == logs.id }, "byPane=\(byPane): the closed window stayed")
            adapter.invalidate()
            await session.shutdown()
            withExtendedLifetime(runtime) {}
        }
    }

    /// A window none of whose panes tmux has numbered shows no number, and its close copy falls back to its position.
    func testAWindowWithoutPaneIndexesHasNoNumber() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "" }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm")],
            panes: [pane(id: 10, windowID: 1, currentCommand: "zsh")],
            activeWindowID: 1
        ))
        for _ in 0..<20 { await Task.yield() }
        let projection = adapter.windowSelectionSheetRenderProjection()
        XCTAssertNil(projection.windows.first?.tmuxIndex)
        XCTAssertEqual(TerminalNavigationProjection.windows(projection).map(\.index), [nil])
        XCTAssertEqual(projection.windows.first?.closeConfirmation?.action, "Close Window 1")

        await session.shutdown()
    }

    /// The overview is an unzoomed window showing more than one pane: not a zoomed window, nor one pane.
    func testZoomedWindowIsNotAnOverview() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )

        session.handleTopology(topology(zoomed: false, activePaneID: 11, paneCount: 2))
        let split = adapter.terminalScreenPresentationProjection.viewport
        XCTAssertTrue(split.isOverview)
        XCTAssertNotNil(split.paneOutline,
                      "the overview outlines the selected pane")

        session.handleTopology(topology(zoomed: true, activePaneID: 11, paneCount: 2))
        XCTAssertFalse(adapter.terminalScreenPresentationProjection.viewport.isOverview)

        session.handleTopology(topology(zoomed: false, activePaneID: 10, paneCount: 1))
        XCTAssertFalse(adapter.terminalScreenPresentationProjection.viewport.isOverview)

        await session.shutdown()
    }

    func testServerZoomProjectsOnlyActivePaneAcrossFullWindow() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )

        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "zoom-test",
            windows: [
                TmuxSessionController.WindowInfo(
                    id: 1,
                    name: "zoomed",
                    active: true,
                    zoomed: true,
                    width: 80,
                    height: 24,
                    activePaneID: 11
                )
            ],
            panes: [
                pane(
                    id: 10,
                    windowID: 1,
                    width: 39,
                    currentCommand: "nvim",
                    currentPath: "/work/editor"
                ),
                pane(
                    id: 11,
                    windowID: 1,
                    x: 40,
                    width: 40,
                    currentCommand: "node",
                    currentPath: "/work/server"
                )
            ],
            activeWindowID: 1
        ))

        let viewport = adapter.terminalScreenPresentationProjection.viewport
        XCTAssertTrue(viewport.isServerZoomed)
        XCTAssertEqual(viewport.panes[0].visibleFrame, nil)
        XCTAssertEqual(viewport.paneLines, [], "a zoomed pane has no divider")
        XCTAssertEqual(
            viewport.panes[1].visibleFrame,
            .init(x: 0, y: 0, columns: 80, rows: 24)
        )
        XCTAssertEqual(
            viewport.panes[1].normalFrame,
            .init(x: 40, y: 0, columns: 40, rows: 24)
        )

        let windowID = try XCTUnwrap(
            adapter.windowSelectionSheetRenderProjection().selectedWindowID
        )
        let panePicker = adapter.paneSelectionSheetRenderProjection(topLevelID: windowID)
        XCTAssertTrue(panePicker.isServerZoomed)
        XCTAssertEqual(
            panePicker.panes.compactMap(\.frame),
            [
                .init(x: 0, y: 0, columns: 39, rows: 24),
                .init(x: 40, y: 0, columns: 40, rows: 24),
            ],
            "the picker must keep canonical unzoomed geometry while the viewport is zoomed"
        )
        XCTAssertEqual(panePicker.panes.map(\.currentCommand), ["nvim", "node"])
        XCTAssertEqual(panePicker.panes.map(\.currentPath), ["/work/editor", "/work/server"])

        await session.shutdown()
    }

    /// Another window's panes are named by what they run, as the current window's are, not "Pane 1".
    func testAnotherWindowsPanesAreNamedByWhatTheyRun() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "names",
            windows: [
                window(id: 1, active: true, paneID: 10, name: "editor", zoomed: false),
                window(id: 2, active: false, paneID: 21, name: "logs", zoomed: false),
            ],
            panes: [
                pane(id: 10, windowID: 1, currentCommand: "vim", currentPath: "/Users/kyle/src"),
                pane(id: 20, windowID: 2, width: 40, currentCommand: "zsh", currentPath: "/tmp"),
                pane(id: 21, windowID: 2, x: 41, width: 39, currentCommand: "zsh", currentPath: "/var/log"),
            ],
            activeWindowID: 1
        ))

        let windows = adapter.windowSelectionSheetRenderProjection().windows
        let other = TerminalNavigationProjection.panes(adapter.paneSelectionSheetRenderProjection(topLevelID: windows[1].id))
        XCTAssertEqual(other.map(\.title), ["zsh (1)", "zsh (2)"])
        XCTAssertEqual(other.map(\.detail), ["/tmp", "/var/log"])
        XCTAssertEqual(other.map(\.isCurrent), [false, true], "tmux's active pane there")

        await session.shutdown()
    }

    /// Removing a window asks first, saying how many panes close with it; removing a pane asks only when it
    /// is its window's only pane, since that can close the window.
    func testRemovalsAskWhereTmuxSessionsAskFirst() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "removal-test",
            windows: [
                window(id: 1, active: true, paneID: 10, name: "editor", zoomed: false),
                window(id: 2, active: false, paneID: 20, name: "logs", zoomed: false)
            ],
            panes: [
                pane(id: 10, windowID: 1, width: 40),
                pane(id: 11, windowID: 1, x: 41, width: 39),
                pane(id: 20, windowID: 2)
            ],
            activeWindowID: 1
        ))

        let windows = adapter.windowSelectionSheetRenderProjection().windows
        XCTAssertEqual(windows.map(\.closeConfirmation), [
            GhosttyCloseConfirmation(
                title: "Close Window?",
                message: "This will close Window 1 and 2 panes.",
                action: "Close Window 1"
            ),
            GhosttyCloseConfirmation(
                title: "Close Window?",
                message: "This will close Window 2 and 1 pane.",
                action: "Close Window 2"
            ),
        ])
        let question = GhosttyCloseConfirmation(
            title: "Close this pane?",
            message: "Anything running in it stops.",
            action: "Close Pane"
        )
        let lone = GhosttyCloseConfirmation(
            title: "Close this pane?",
            message: "Anything running in it stops. This is the only pane in the window, so closing it can close the window too.",
            action: "Close Pane"
        )
        XCTAssertEqual(
            adapter.paneSelectionSheetRenderProjection(topLevelID: windows[0].id).panes.map(\.closeConfirmation),
            [question, question]
        )
        XCTAssertEqual(
            adapter.paneSelectionSheetRenderProjection(topLevelID: windows[1].id).panes.map(\.closeConfirmation),
            [lone]
        )

        await session.shutdown()
    }

    func testWindowProjectionReflectsEmittedTopologyImmediately() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )

        let twoWindows = TmuxSessionController.TopologySnapshot(
            sessionName: "fresh-test",
            windows: [
                window(id: 1, active: true, paneID: 10, name: "editor"),
                window(id: 2, active: false, paneID: 20, name: "logs")
            ],
            panes: [pane(id: 10, windowID: 1), pane(id: 20, windowID: 2)],
            activeWindowID: 1
        )
        session.handleTopology(twoWindows)

        let first = adapter.windowSelectionSheetRenderProjection()
        XCTAssertEqual(
            first.windows.count, 2,
            "the first emitted topology must project immediately, not lag one update behind"
        )
        XCTAssertEqual(first.windows.map(\.displayName), ["editor", "logs"])
        let firstPaneSurfaceID = try XCTUnwrap(first.windows.first?.focusedPreviewPaneID)
        XCTAssertEqual(adapter.tmuxPaneID(for: firstPaneSurfaceID), 10)
        XCTAssertTrue(
            first.previewLeafIDs.isEmpty,
            "topology cards must not submit captures before their local surfaces exist"
        )

        let oneWindow = TmuxSessionController.TopologySnapshot(
            sessionName: "fresh-test",
            windows: [window(id: 1, active: true, paneID: 10, name: "renamed")],
            panes: [pane(id: 10, windowID: 1)],
            activeWindowID: 1
        )
        session.handleTopology(oneWindow)

        let second = adapter.windowSelectionSheetRenderProjection()
        XCTAssertEqual(
            second.windows.count, 1,
            "removing a non-current window must drop its tile on the same topology update"
        )
        XCTAssertEqual(second.windows.first?.totalCount, 1)
        XCTAssertEqual(second.windows.first?.displayName, "renamed")

        await session.shutdown()
    }

    func testNameOnlyTopologyUpdatePreservesSurfaceIdentityAndCardTarget() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )

        let initial = TmuxSessionController.TopologySnapshot(
            sessionName: "rename-test",
            windows: [window(id: 1, active: true, paneID: 10, name: "editor")],
            panes: [pane(id: 10, windowID: 1)],
            activeWindowID: 1
        )
        session.handleTopology(initial)
        let before = adapter.windowSelectionSheetRenderProjection()
        let beforeWindowID = try XCTUnwrap(before.windows.first?.id)
        let beforePaneID = try XCTUnwrap(before.windows.first?.focusedPreviewPaneID)

        let renamed = TmuxSessionController.TopologySnapshot(
            sessionName: "rename-test",
            windows: [window(id: 1, active: true, paneID: 10, name: "déploy-漢字")],
            panes: [pane(id: 10, windowID: 1)],
            activeWindowID: 1
        )
        session.handleTopology(renamed)
        let after = adapter.windowSelectionSheetRenderProjection()

        XCTAssertEqual(after.windows.first?.displayName, "déploy-漢字")
        XCTAssertEqual(after.windows.first?.id, beforeWindowID)
        XCTAssertEqual(after.windows.first?.focusedPreviewPaneID, beforePaneID)

        await session.shutdown()
    }

    func testPendingPaneSelectionUsesItsPresentationAndFailedSelectionRestoresReadyPane() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) {
                continuation.resume(with: $0)
            }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        let layout = "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]"
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 \(layout) \(layout) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        let hydration = (5...13).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
        let firstPane = try XCTUnwrap(session.surfacesByPaneID[0])
        let secondPane = try XCTUnwrap(session.surfacesByPaneID[1])
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(firstPane.renderer.view)
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where firstPane.renderer.presentation != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(firstPane.renderer.presentation, .ready)
        XCTAssertEqual(secondPane.renderer.presentation, .pending, "a hydrated unattached pane is not ready")
        XCTAssertEqual(
            TerminalReadinessProjector.runtimeState(adapter.terminalScreenPresentationProjection.readiness),
            .connected
        )
        XCTAssertTrue(adapter.terminalInteractionProjection.isInputAvailable)

        let secondSurfaceID = try XCTUnwrap(adapter.terminalScreenPresentationProjection.viewport.panes
            .first(where: { adapter.tmuxPaneID(for: $0.id) == 1 })?.id)
        _ = adapter.focusPane(secondSurfaceID)
        let pending = adapter.terminalScreenPresentationProjection
        XCTAssertEqual(pending.readiness.selectedActiveLeafID, secondSurfaceID)
        XCTAssertEqual(pending.readiness.selectedPanePresentation, .pending)
        XCTAssertEqual(TerminalReadinessProjector.runtimeState(pending.readiness), .connecting)
        XCTAssertFalse(adapter.terminalInteractionProjection.isInputAvailable)
        XCTAssertEqual(adapter.sendInputToFocusedSurface("must not be sent"), .surfaceRejected)
        XCTAssertEqual(session.presentation(for: 0), .ready, "the first pane remains ready during pending selection")

        session.handleRequestFailedForTesting(.selectPane)
        let restored = adapter.terminalScreenPresentationProjection
        XCTAssertEqual(adapter.tmuxPaneID(for: try XCTUnwrap(restored.readiness.selectedActiveLeafID)), 0)
        XCTAssertEqual(restored.readiness.selectedPanePresentation, .ready)
        XCTAssertEqual(TerminalReadinessProjector.runtimeState(restored.readiness), .connected)
        XCTAssertTrue(adapter.terminalInteractionProjection.isInputAvailable)

        adapter.invalidate()
        await session.shutdown()
    }

    /// A tap on the pane tmux already has active changes nothing tmux reports, so it leaves no focus waiting for
    /// tmux's word: when the shell then makes another pane active (`tmux split-window` typed in it), the screen
    /// follows tmux.
    func testATapOnTheActivePaneLeavesTheFocusToTmux() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) {
                continuation.resume(with: $0)
            }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        let layout = "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]"
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 \(layout) \(layout) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        let hydration = (5...13).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
        func focusedPane() -> TmuxPaneID? {
            adapter.terminalScreenPresentationProjection.readiness.selectedActiveLeafID
                .flatMap { adapter.tmuxPaneID(for: $0) }
        }
        XCTAssertEqual(focusedPane(), 0)

        let firstSurfaceID = try XCTUnwrap(adapter.terminalScreenPresentationProjection.viewport.panes
            .first(where: { adapter.tmuxPaneID(for: $0.id) == 0 })?.id)
        _ = adapter.focusPane(firstSurfaceID)
        await drain(session.controller)
        session.controller.pump(Data("%window-pane-changed @0 %1\n".utf8))
        await drain(session.controller)

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while focusedPane() != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(focusedPane(), 1, "the tap's focus outlived tmux's change of active pane")

        adapter.invalidate()
        await session.shutdown()
    }

    /// A tap on a pane in the overview selects it in tmux and never zooms or resizes it.
    func testTapInTheOverviewSelectsAndNeverZooms() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        let written = PasteWriteRecorder()
        session.controller.setOutboundSink { written.append($0) }
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) {
                continuation.resume(with: $0)
            }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        let layout = "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]"
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 \(layout) \(layout) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        let hydration = (5...13).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
        XCTAssertTrue(adapter.terminalScreenPresentationProjection.viewport.isOverview)
        let before = written.allLines.count

        let secondSurfaceID = try XCTUnwrap(adapter.terminalScreenPresentationProjection.viewport.panes
            .first(where: { adapter.tmuxPaneID(for: $0.id) == 1 })?.id)
        _ = adapter.focusPane(secondSurfaceID)
        await drain(session.controller)

        let sent = Array(written.allLines.dropFirst(before))
        XCTAssertTrue(sent.contains("select-pane -Z -t %1"), "\(sent)")
        XCTAssertFalse(sent.contains { $0.contains("resize-pane") }, "\(sent)")

        adapter.invalidate()
        await session.shutdown()
    }

    /// A clipboard paste and the composer's paste each reach tmux as a paste through a buffer, for
    /// the pane they were sent to. The app adds no bracket and converts no line end: tmux, which
    /// knows what the pane's program asked for, does both. The composer's paste and its Enter go to
    /// the pane the composer captured, though the focus moves between them.
    func testPastesReachTmuxAsBufferPastesForTheirPane() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        let written = PasteWriteRecorder()
        session.controller.setOutboundSink { written.append($0) }
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) {
                continuation.resume(with: $0)
            }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        let layout = "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]"
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 \(layout) \(layout) test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        let hydration = (5...13).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
        let firstPane = try XCTUnwrap(session.surfacesByPaneID[0])
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(firstPane.renderer.view)
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where firstPane.renderer.presentation != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(adapter.terminalInteractionProjection.isInputAvailable)
        await drain(session.controller)
        _ = written.takeCommands(namingPane: 0)

        XCTAssertEqual(adapter.sendPasteToFocusedSurface(""), .empty)
        XCTAssertEqual(adapter.sendPasteToFocusedSurface("one\ntwo"), .accepted)
        await drain(session.controller)
        XCTAssertEqual(written.takeCommands(namingPane: 0), [
            "copy-mode -q -t %0",
            "set-buffer -b BUFFER -- \"one\\012two\"",
            "paste-buffer -p -b BUFFER -t %0",
            "paste-buffer -p -b BUFFER -t %1",
            "delete-buffer -b BUFFER",
        ])

        // The composer captured the first pane. The focus moves to the second between the
        // composer's paste and its Enter; both still go to the first.
        let panes = adapter.terminalScreenPresentationProjection.viewport.panes
        let firstSurfaceID = try XCTUnwrap(panes.first(where: { adapter.tmuxPaneID(for: $0.id) == 0 })?.id)
        let secondSurfaceID = try XCTUnwrap(panes.first(where: { adapter.tmuxPaneID(for: $0.id) == 1 })?.id)
        let composed = Task { await adapter.sendPasteAwaitingCommandCompletion("three\nfour", to: firstSurfaceID) }
        for _ in 0..<100 where !written.hasCommands(namingPane: 0) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(written.takeCommands(namingPane: 0), [
            "copy-mode -q -t %0",
            "set-buffer -b BUFFER -- \"three\\012four\"",
            "paste-buffer -p -b BUFFER -t %0",
            "paste-buffer -p -b BUFFER -t %1",
            "delete-buffer -b BUFFER",
        ])

        _ = adapter.focusPane(secondSurfaceID)
        await drain(session.controller)
        XCTAssertEqual(adapter.tmuxPaneID(for: try XCTUnwrap(
            adapter.terminalScreenPresentationProjection.readiness.selectedActiveLeafID
        )), 1)
        _ = written.takeCommands(namingPane: 0)
        let entered = Task {
            await adapter.sendKeyEventAwaitingCommandCompletion(
                GhosttySurfaceKeyEvent(action: .press, keyCode: .enter),
                to: firstSurfaceID
            )
        }
        for _ in 0..<100 where !written.hasCommands(namingPane: 0) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(written.takeCommands(namingPane: 0), ["send-keys -H -t %0 0d"])

        adapter.invalidate()
        await session.shutdown()
        let delivered = await (composed.value, entered.value)
        XCTAssertFalse(delivered.0, "the session ended before tmux answered the paste")
        XCTAssertFalse(delivered.1, "the session ended before tmux answered the Enter")
    }

    /// A join-pane tmux refuses counts as a refused pane move, which the menu's pending Move watches; other
    /// failures don't.
    func testARefusedJoinPaneReachesThePaneMoveFailures() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        XCTAssertEqual(adapter.paneMoveFailures, 0)
        session.handleRequestFailedForTesting(.splitPane)
        XCTAssertEqual(adapter.paneMoveFailures, 0, "only a refused join-pane is a refused move")
        session.handleRequestFailedForTesting(.joinPane)
        XCTAssertEqual(adapter.paneMoveFailures, 1)
        session.handleRequestFailedForTesting(.joinPane)
        XCTAssertEqual(adapter.paneMoveFailures, 2, "each refusal counts, even the same request again")
        adapter.invalidate()
        await session.shutdown()
    }

    /// A moved window's number changes, so the titles query, which reads each window's number, asks again.
    func testMoveWindowAsksForIndexesAgain() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        var queries = 0
        adapter.paneTitlesQuery = { _ in
            queries += 1
            return "%10 0 0\t\tzsh\tzsh\n"
        }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "init",
            windows: [window(id: 1, active: true, paneID: 10, name: "voiceterm")],
            panes: [pane(id: 10, windowID: 1, currentCommand: "zsh")],
            activeWindowID: 1
        ))
        for _ in 0..<20 { await Task.yield() }
        let windowID = try XCTUnwrap(adapter.windowSelectionSheetRenderProjection().windows.first?.id)
        let before = queries

        XCTAssertEqual(adapter.moveTopLevel(windowID, toIndex: 5), .queued)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(queries, before + 1, "the window's new number wasn't read")

        adapter.invalidate()
        await session.shutdown()
    }

    /// A session whose controller writes to `written`, with window `logs` (@1, panes %10 and %11, the screen's) and
    /// window `build` (@2, panes %20 and %21, %21 its active one).
    private func twoWindowSession(
        runtime: GhosttyKitRuntime
    ) async throws -> (TmuxTerminalSession, TmuxTerminalScreenAdapter, PasteWriteRecorder) {
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        let written = PasteWriteRecorder()
        session.controller.setOutboundSink { written.append($0) }
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "" }
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) {
                continuation.resume(with: $0)
            }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        session.handleTopology(TmuxSessionController.TopologySnapshot(
            sessionName: "main",
            windows: [
                window(id: 1, active: true, paneID: 10, name: "logs", zoomed: false),
                window(id: 2, active: false, paneID: 21, name: "build", zoomed: false),
            ],
            panes: [
                pane(id: 10, windowID: 1, width: 40), pane(id: 11, windowID: 1, x: 41, width: 39),
                pane(id: 20, windowID: 2, width: 40), pane(id: 21, windowID: 2, x: 41, width: 39),
            ],
            activeWindowID: 1
        ))
        for _ in 0..<20 { await Task.yield() }
        return (session, adapter, written)
    }

    private func topLevelID(_ adapter: TmuxTerminalScreenAdapter, named name: String) throws -> UUID {
        try XCTUnwrap(adapter.windowSelectionSheetRenderProjection().windows.first { $0.displayName == name }?.id)
    }

    /// A window's Split splits that window's active pane, not the pane on screen in another window.
    func testSplitTopLevelSplitsThatWindowsActivePane() async throws {
        let runtime = try GhosttyKitRuntime()
        let (session, adapter, written) = try await twoWindowSession(runtime: runtime)
        let build = try topLevelID(adapter, named: "build")
        let before = written.allLines.count

        XCTAssertEqual(adapter.splitTopLevel(build, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT), .queued)
        XCTAssertEqual(adapter.splitTopLevel(build, direction: GHOSTTY_SPLIT_DIRECTION_DOWN), .queued)
        await drain(session.controller)

        let sent = Array(written.allLines.dropFirst(before))
        XCTAssertTrue(sent.contains("split-window -h -t %21"), "\(sent)")
        XCTAssertTrue(sent.contains("split-window -v -t %21"), "\(sent)")
        XCTAssertFalse(sent.contains { $0.contains("split-window") && $0.contains("%10") }, "split the pane on screen: \(sent)")
        XCTAssertFalse(adapter.splitTopLevel(UUID(), direction: GHOSTTY_SPLIT_DIRECTION_RIGHT).isHandled, "a window it doesn't know")
        XCTAssertEqual(adapter.splitTopLevelInteractionEffect(build), .refocusOnly)
        XCTAssertEqual(adapter.splitTopLevelInteractionEffect(UUID()), .none, "a window it doesn't know")

        adapter.invalidate()
        await session.shutdown()
    }

    func testSelectLayoutSendsSelectLayoutForTheWindow() async throws {
        let runtime = try GhosttyKitRuntime()
        let (session, adapter, written) = try await twoWindowSession(runtime: runtime)
        let build = try topLevelID(adapter, named: "build")
        let before = written.allLines.count

        XCTAssertEqual(adapter.selectLayout(build, .mainVertical), .queued)
        await drain(session.controller)

        XCTAssertTrue(Array(written.allLines.dropFirst(before)).contains("select-layout -t @2 main-vertical"), "\(written.allLines)")

        adapter.invalidate()
        await session.shutdown()
    }

    /// Detach Others goes on past a client tmux can't find, one that detached by itself after the list, and reports
    /// the first failure once at the end.
    func testDetachOthersGoesOnPastAClientThatFails() async {
        struct Gone: Error {}
        var tried: [String] = []
        let error = await TmuxTerminalScreenAdapter.detachEach(["/dev/a", "/dev/b", "/dev/c", "/dev/d"]) { name in
            tried.append(name)
            if name == "/dev/b" || name == "/dev/c" { throw Gone() }
        }
        XCTAssertEqual(tried, ["/dev/a", "/dev/b", "/dev/c", "/dev/d"], "it stopped at the first failure")
        XCTAssertTrue(error is Gone)
        let none = await TmuxTerminalScreenAdapter.detachEach(["/dev/a"]) { _ in }
        XCTAssertNil(none)
    }

    /// The menu's window Move: to a free number, move-window; to a taken one, swap-window with its window.
    func testAWindowMoveIsMoveWindowOrSwapWindow() async throws {
        let runtime = try GhosttyKitRuntime()
        let (session, adapter, written) = try await twoWindowSession(runtime: runtime)
        let logs = try topLevelID(adapter, named: "logs")
        let build = try topLevelID(adapter, named: "build")
        let before = written.allLines.count

        XCTAssertEqual(adapter.moveTopLevel(logs, .toIndex(5)), .queued)
        XCTAssertEqual(adapter.moveTopLevel(logs, .swap(with: build)), .queued)
        XCTAssertFalse(adapter.moveTopLevel(logs, .swap(with: UUID())).isHandled, "a swap with a window it doesn't know")
        await drain(session.controller)

        let sent = Array(written.allLines.dropFirst(before))
        XCTAssertEqual(
            sent.filter { $0.hasPrefix("move-window") || $0.hasPrefix("swap-window") },
            ["move-window -d -s @1 -t :5", "swap-window -s @1 -t @2"]
        )

        adapter.invalidate()
        await session.shutdown()
    }

    func testSelectedPaneFailureOverridesCommandFailureWithoutAnotherSelectionInheritingIt() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(
            session: session,
            initialViewportHandler: { _, _, _ in },
            viewportStabilityHandler: { _ in }
        )
        session.handleTopology(topology(zoomed: false, activePaneID: 10, paneCount: 2))
        session.handleStateForTesting(.ready)
        session.handleRendererFailureForTesting(11)
        XCTAssertEqual(adapter.terminalScreenPresentationProjection.readiness.selectedPanePresentation, .pending)
        XCTAssertEqual(
            TerminalReadinessProjector.runtimeState(adapter.terminalScreenPresentationProjection.readiness),
            .connecting
        )

        session.handleRequestFailedForTesting(.splitPane)
        session.handleTopology(topology(zoomed: false, activePaneID: 11, paneCount: 2))
        let failed = adapter.terminalScreenPresentationProjection
        guard case .failed(let reason) = failed.readiness.selectedPanePresentation else {
            adapter.invalidate()
            await session.shutdown()
            return XCTFail("the selected pane's missing renderer must expose a repairable failure")
        }
        XCTAssertEqual(reason.kind, .runtime)
        XCTAssertEqual(failed.statusOverlay, .failed(message: reason.message, reason: reason))
        XCTAssertEqual(TerminalReadinessProjector.runtimeState(failed.readiness), .disconnected(reason))
        XCTAssertFalse(adapter.terminalInteractionProjection.isInputAvailable)

        session.handleTopology(topology(zoomed: false, activePaneID: 10, paneCount: 2))
        XCTAssertEqual(adapter.terminalScreenPresentationProjection.readiness.selectedPanePresentation, .pending)
        XCTAssertEqual(
            TerminalReadinessProjector.runtimeState(adapter.terminalScreenPresentationProjection.readiness),
            .connecting,
            "presentation failures belong to the selected pane, not the entire control connection"
        )
        adapter.invalidate()
        await session.shutdown()
    }

    /// The UI tests' simulated server answers every command an attach sends, in order, so its pane
    /// takes input. It falls out of step when the client or the session controller sends another.
    func testTheUITestingServerTranscriptAttachesAPaneThatTakesInput() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: [VoiceMuxAppDependencies.uiTestingTmuxTranscript()]),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            zoomOwner: TmuxZoomOwner(serverID: UUID())
        )
        let adapter = TmuxTerminalScreenAdapter()
        adapter.activate(session: session, initialViewportHandler: { _, _, _ in }, viewportStabilityHandler: { _ in })
        session.updateViewportMeasurement(try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        )))
        session.connect(viewport: TmuxControlViewport(columns: 83, rows: 44, pixelWidth: 0, pixelHeight: 0))
        for _ in 0..<100 where session.surfacesByPaneID[0] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pane = try XCTUnwrap(session.surfacesByPaneID[0], "the pane was never loaded")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(pane.renderer.view)
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where !adapter.terminalInteractionProjection.isInputAvailable {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(pane.renderer.presentation, .ready)
        XCTAssertTrue(adapter.terminalInteractionProjection.isInputAvailable)
        adapter.invalidate()
        await session.shutdown()
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}

/// The commands the controller wrote for one pane or through a paste buffer, with this client's own
/// buffer name replaced by `BUFFER` and a paste's query cut down to its command and target.
private final class PasteWriteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var written = Data()

    func append(_ data: Data) {
        lock.withLock { written.append(data) }
    }

    /// Every line written so far.
    var allLines: [String] {
        lock.withLock { String(decoding: written, as: UTF8.self).split(separator: "\n").map(String.init) }
    }

    func hasCommands(namingPane pane: Int) -> Bool {
        lock.withLock { !Self.commands(in: written, namingPane: pane).isEmpty }
    }

    func takeCommands(namingPane pane: Int) -> [String] {
        lock.withLock {
            defer { written.removeAll() }
            return Self.commands(in: written, namingPane: pane)
        }
    }

    private static func commands(in written: Data, namingPane pane: Int) -> [String] {
        String(decoding: written, as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.contains("-t %\(pane)") || $0.contains("-buffer -b ") }
            .map { line in
                // tmux is asked to check each pane before it pastes into it; what is kept is the paste.
                let command = line.firstMatch(of: #/ '(paste-buffer [^']*)' /#).map { $0.output.1 } ?? line
                return String(command.replacing(#/remux-paste-[0-9a-f]{16}/#, with: "BUFFER"))
            }
    }
}

/// A transport that keeps every command line the client sends, each `;`-separated command its own line, and passes
/// everything on to `inner`.
private final class CommandRecordingTransport: TmuxControlTransport, @unchecked Sendable {
    private let inner: SimulatedTmuxControlTransport
    private let lock = NSLock()
    private var sent: [String] = []

    init(_ inner: SimulatedTmuxControlTransport) { self.inner = inner }

    var lines: [String] { lock.withLock { sent } }
    var receivedBytes: AsyncThrowingStream<Data, Error> { inner.receivedBytes }

    func start(initialViewport: TmuxControlViewport?) async throws {
        try await inner.start(initialViewport: initialViewport)
    }

    func send(_ data: Data) async throws {
        let commands = String(decoding: data, as: UTF8.self).split(separator: "\n")
            .flatMap { $0.components(separatedBy: " ; ") }
        lock.withLock { sent += commands }
        try await inner.send(data)
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async { await inner.close(disposition: disposition) }
    func serverIdentity() async -> TmuxServerIdentity? { await inner.serverIdentity() }
}
