import Foundation
import XCTest

@testable import VoiceMux

@MainActor
final class TmuxSessionControllerClientSizeTests: TmuxControllerTestCase {
    func testCrossWindowSelectionCommandPolicy() {
        XCTAssertEqual(
            TmuxSessionController.crossWindowSelectionCommands(
                windowID: 2,
                activePaneID: 20,
                preferredPaneID: 20
            ),
            ["select-window -t @2"]
        )
        XCTAssertEqual(
            TmuxSessionController.crossWindowSelectionCommands(
                windowID: 2,
                activePaneID: 20,
                preferredPaneID: 21
            ),
            ["select-pane -Z -t %21", "select-window -t @2"]
        )
        XCTAssertEqual(
            TmuxSessionController.crossWindowSelectionCommands(
                windowID: 2,
                activePaneID: 20,
                preferredPaneID: nil
            ),
            ["select-window -t @2"]
        )
    }

    func testPaneCurrentDirectoryUsesOneTargetedCommandAndReturnsItsBody() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        let query = Task {
            try await harness.controller.paneCurrentDirectory(for: 1)
        }
        try await waitUntil("current-directory query was not written") {
            harness.recorder.hasWrites
        }
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["display-message -p -t %1 '#{pane_current_path}'\n"]
        )

        harness.controller.pump(Data(responseBlock(
            commandNumber: &nextCommandNumber,
            body: "/Users/macbook/scratchpad\n"
        ).utf8))
        let currentDirectory = try await query.value
        XCTAssertEqual(currentDirectory, "/Users/macbook/scratchpad")
    }

    func testPaneCurrentDirectoryReturnsCommandFailureWithoutRequestFailureUI() async throws {
        let requestFailure = expectation(description: "no request failure callback")
        requestFailure.isInverted = true
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: .init(onRequestFailed: { _ in requestFailure.fulfill() })
        )
        var nextCommandNumber = harness.nextCommandNumber

        let query = Task {
            try await harness.controller.paneCurrentDirectory(for: 1)
        }
        try await waitUntil("current-directory query was not written") {
            harness.recorder.hasWrites
        }
        _ = harness.recorder.takeStrings()
        harness.controller.pump(Data(errorBlock(
            commandNumber: &nextCommandNumber,
            body: "can't find pane: %1"
        ).utf8))

        do {
            _ = try await query.value
            XCTFail("expected the query to fail")
        } catch {
            XCTAssertEqual(
                error as? TmuxSessionController.PaneCurrentDirectoryError,
                .commandFailed("can't find pane: %1")
            )
        }
        await fulfillment(of: [requestFailure], timeout: 0.05)
    }

    func testWindowPaneMetadataRefreshDrainsOneRequest() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )

        harness.controller.requestRefreshWindowPaneMetadata(windowID: 0)
        await drain(harness.controller)

        let writes = harness.recorder.takeStrings()
        XCTAssertEqual(writes.count, 1)
        XCTAssertFalse(try XCTUnwrap(writes.first).isEmpty)
    }

    func testWindowPaneMetadataRefreshIgnoresUnknownWindow() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )

        harness.controller.requestRefreshWindowPaneMetadata(windowID: 99)
        await drain(harness.controller)

        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testShutdownResumesOutstandingPaneCurrentDirectoryQuery() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        let query = Task {
            try await harness.controller.paneCurrentDirectory(for: 1)
        }
        try await waitUntil("current-directory query was not written") {
            harness.recorder.hasWrites
        }
        _ = harness.recorder.takeStrings()

        await shutDown(harness.controller)

        do {
            _ = try await query.value
            XCTFail("expected shutdown to fail the query")
        } catch {
            XCTAssertEqual(
                error as? TmuxSessionController.PaneCurrentDirectoryError,
                .sessionUnavailable
            )
        }
    }

    func testSideBySideNavigationCoalescesOnEachRevisit() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            ("%window-pane-changed @0 %1\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(2)])

        harness.controller.pump(Data(
            ("%window-pane-changed @0 %2\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)

        harness.controller.requestSelectPane(paneID: 1)
        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            ("%window-pane-changed @0 %1\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(2)])
    }

    func testPaneNavigationWaitsWhenCommandEndsBeforeTopology() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        harness.controller.requestSelectPane(paneID: 0)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            (responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "command completion must not admit the deferred intent against stale topology"
        )

        harness.controller.pump(Data(
            "%window-pane-changed @0 %1\n".utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(0)])

        harness.controller.pump(Data(
            ("%window-pane-changed @0 %0\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testPaneNavigationUsesTopologyThatArrivedBeforeCompletion() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data("%window-pane-changed @0 %1\n".utf8))
        await drain(harness.controller)
        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "the outstanding mutation must still coalesce later navigation"
        )

        harness.controller.pump(Data(
            (responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(2)])
    }

    /// tmux 3.8 moves a zoom with `select-pane -Z` by unzooming the window, selecting the pane and zooming it again,
    /// and says so in one write. Main hears only where the write ends: a window shown split for a frame between two
    /// zoomed panes is the switch's blip.
    func testAZoomedSwitchReachesMainWithoutTheSplitTmuxPassesThrough() async throws {
        let topologyRecorder = ControllerTopologyRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3,
            callbacks: .init(onTopology: { topologyRecorder.append($0) })
        )
        topologyRecorder.clear()
        let split = "85ff,83x44,0,0{27x44,0,0,0,27x44,28,0,1,27x44,56,0,2}"
        let onSecond = "b7de,83x44,0,0,1"

        harness.controller.pump(Data((
            "%layout-change @0 \(split) \(split) *\n"
                + "%window-pane-changed @0 %1\n"
                + "%layout-change @0 \(split) \(onSecond) *Z\n"
        ).utf8))
        await drain(harness.controller)
        try await waitUntil("the switch never reached main") {
            topologyRecorder.latest?.windows.first?.activePaneID == 1 && topologyRecorder.latest?.windows.first?.zoomed == true
        }

        let shown = topologyRecorder.all.compactMap(\.windows.first).map { "\($0.activePaneID.map(String.init(describing:)) ?? "nil") zoomed=\($0.zoomed)" }
        XCTAssertEqual(shown, ["1 zoomed=true"], "main drew a topology tmux passed through")
    }

    func testPaneNavigationWaitsWhenSubmittedAfterCompletionBeforeTopology() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            (responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "a successful mutation remains pending until newer topology arrives"
        )

        harness.controller.pump(Data(
            "%window-pane-changed @0 %1\n".utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(2)])
    }

    func testPaneNavigationReevaluatesImmediatelyAfterCommandError() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            (errorBlock(commandNumber: &nextCommandNumber, body: "can't find pane: %1")
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(2)])
    }

    func testFailedSelectionRetriesTheLatestTarget() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            (errorBlock(commandNumber: &nextCommandNumber, body: "can't find pane: %1")
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["select-pane -Z -t %1\n"],
            "the latest selection is retried after the first command fails"
        )

        harness.controller.pump(Data(
            ("%window-pane-changed @0 %1\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testRepeatedCrossWindowUnzoomedSelectionDoesNotQueueSecondSelection() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.splitTargetWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectWindow(windowID: 1, preferredPaneID: 1)
        harness.controller.requestSelectWindow(windowID: 1, preferredPaneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window -t @1\n"])

        harness.controller.pump(Data(
            ("%session-window-changed $42 @1\n"
                + responseBlock(commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "the repeated intent must re-evaluate as zero after the first selection"
        )
    }

    func testExplicitZoomRunsAfterUnzoomedWindowSelection() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.splitTargetWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectWindow(windowID: 1, preferredPaneID: 1)
        harness.controller.requestSetPaneZoomed(paneID: 1, zoomed: true)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window -t @1\n"])

        harness.controller.pump(Data(
            ("%session-window-changed $42 @1\n"
                + responseBlock(commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        assertCommandWrite(
            harness.recorder.takeStrings(),
            command: "resize-pane -t %1 ; resize-pane -Z -t %1"
        )
    }

    func testExplicitUnzoomUnzoomsAnAuthoritativelyZoomedWindow() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneSameColumnZoomedWindow,
            expectedPaneCount: 2
        )

        harness.controller.requestSetPaneZoomed(paneID: 0, zoomed: false)
        await drain(harness.controller)

        assertCommandWrite(
            harness.recorder.takeStrings(),
            command: "resize-pane -t @0"
        )
    }

    func testWindowSelectionLeavesZoomedSourceWindowUntouched() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.zoomedSourceAndTargetWindow,
            expectedPaneCount: 3
        )

        harness.controller.requestSelectWindow(
            windowID: 1,
            preferredPaneID: 2
        )
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["select-window -t @1\n"]
        )
    }

    func testLifecycleCleanupUnzoomsEveryOwnedZoomedWindowInItsOwnLine() async throws {
        let owner = Self.zoomOwner
        let harness = try await readyController(
            listWindowsBody: Self.twoZoomedWindows,
            expectedPaneCount: 4,
            zoomOwner: owner,
            zoomMarks: "@0 1 \(owner.id)\n@1 1 \(owner.id)\n"
        )

        harness.controller.requestReleaseZoom()
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.ensureUnzoomed(0, owner) + "\n" + Self.ensureUnzoomed(1, owner) + "\n"]
        )
    }

    func testGlobalDefaultZoomsEveryRequestedMultipaneWindowInOneWrite() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoUnzoomedWindows,
            expectedPaneCount: 4
        )

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["resize-pane -t @0 ; resize-pane -Z -t @0\nresize-pane -t @1 ; resize-pane -Z -t @1\n"]
        )
    }

    func testOwnedZoomMarksEachWindowItZooms() async throws {
        let owner = Self.zoomOwner
        let harness = try await readyController(
            listWindowsBody: Self.twoUnzoomedWindows,
            expectedPaneCount: 4,
            zoomOwner: owner
        )

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.ensureZoomed(0, owner) + "\n" + Self.ensureZoomed(1, owner) + "\n"]
        )
    }

    func testReleaseUnzoomsOwnedWindowsAndClearsOnlyThisOwnersMarks() async throws {
        let owner = Self.zoomOwner
        let harness = try await readyController(
            listWindowsBody: Self.twoZoomedWindows,
            expectedPaneCount: 4,
            zoomOwner: owner,
            zoomMarks: "@0 1 \(owner.id)\n@1 1 another-phone\n"
        )

        harness.controller.requestReleaseZoom()
        await drain(harness.controller)

        XCTAssertEqual(harness.recorder.takeStrings(), [Self.ensureUnzoomed(0, owner) + "\n"])
    }

    func testGlobalDefaultSendsNothingWhenEveryWindowAlreadyMatches() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoZoomedWindows,
            expectedPaneCount: 4
        )

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        await drain(harness.controller)

        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testLatestGlobalZoomSettingGoesOutWithoutWaitingForAnInFlightZoom() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneUnzoomedWindow,
            expectedPaneCount: 2
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        harness.controller.setZoomMultipaneWindowsByDefault(false)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["resize-pane -t @1 ; resize-pane -Z -t @1\n", "resize-pane -t @1\n"]
        )

        let layout = "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}"
        harness.controller.pump(Data(
            (responseBlocks(count: 3, commandNumber: &nextCommandNumber)
                + "%layout-change @1 \(layout) b7de,83x44,0,0,1 *Z\n").utf8
        ))
        await drain(harness.controller)

        // Zooming widened pane 1, so its terminal is recaptured from tmux.
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.paneRecapture(1)])
    }

    func testGlobalZoomIsNotDiscardedByLaterPaneNavigation() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneUnzoomedWindow,
            expectedPaneCount: 2
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 2)
        harness.controller.setZoomMultipaneWindowsByDefault(true)
        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["select-pane -Z -t %2\n", "resize-pane -t @1 ; resize-pane -Z -t @1\n"]
        )

        harness.controller.pump(Data(
            ("%window-pane-changed @1 %2\n"
                + responseBlock(commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-pane -Z -t %1\n"])

        let layout = "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}"
        harness.controller.pump(Data(
            (responseBlocks(count: 2, commandNumber: &nextCommandNumber)
                + "%layout-change @1 \(layout) b7df,83x44,0,0,2 *Z\n").utf8
        ))
        await drain(harness.controller)

        // Zooming widened pane 2, so its terminal is recaptured from tmux.
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.paneRecapture(2)])
    }

    /// A switch to another pane of a zoomed window widens it to the window, which the tmux client can't follow, so it
    /// recaptured the pane once the layout arrived, a round trip after the switch, and replayed the program's reprint
    /// after the capture. The recapture now goes in the same write as the switch: tmux captures the pane right after
    /// switching, its replies come with the layout, and it isn't captured again once the layout arrives. (The pane
    /// left, narrowed to its cell, is recaptured by the client as before.)
    func testZoomedPaneSwitchAsksForTheArrivingPanesRecaptureInTheSameWrite() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-pane -Z -t %1\n" + Self.paneRecapture(1)])

        let layout = "85ff,83x44,0,0{27x44,0,0,0,27x44,28,0,1,27x44,56,0,2}"
        harness.controller.pump(Data(
            ("%window-pane-changed @0 %1\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + "%layout-change @0 \(layout) b7de,83x44,0,0,1 *Z\n"
                + responseBlocks(count: 5, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.paneRecapture(0)], "the layout brought a second recapture")
    }

    /// A switch the tmux client can't recapture with yet, here with a client resize in flight, goes out alone, and the
    /// pane is recaptured as before once the resize and the layout have come.
    func testZoomedPaneSwitchDuringAResizeFallsBackToTheRecaptureAfterTheLayout() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )
        var nextCommandNumber = harness.nextCommandNumber
        harness.controller.setClientSize(cols: 83, rows: 40)
        await drain(harness.controller)
        let resize = harness.recorder.takeStrings().joined()
        XCTAssertTrue(resize.contains("refresh-client -C 83x40"), resize)
        let resizeMembers = resize.components(separatedBy: " ; ").count

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)
        let switched = harness.recorder.takeStrings().joined()
        XCTAssertTrue(switched.hasSuffix("select-pane -Z -t %1\n"), switched)
        XCTAssertFalse(switched.contains("capture-pane"), switched)
        let switchCommands = switched.split(separator: "\n").count

        let layout = "617d,83x40,0,0{27x40,0,0,0,27x40,28,0,1,27x40,56,0,2}"
        harness.controller.pump(Data(
            (responseBlocks(count: resizeMembers, commandNumber: &nextCommandNumber)
                + "%window-pane-changed @0 %1\n"
                + responseBlocks(count: switchCommands, commandNumber: &nextCommandNumber)
                + "%layout-change @0 \(layout) a7de,83x40,0,0,1 *Z\n").utf8
        ))
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().joined().contains(Self.paneRecapture(1)),
            "the pane switched to wasn't recaptured after the layout"
        )
    }

    func testWindowNavigationCoalescesRollbackToLatestWindow() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoSinglePaneWindows,
            expectedPaneCount: 2
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectWindow(windowID: 1, preferredPaneID: 1)
        harness.controller.requestSelectWindow(windowID: 0, preferredPaneID: 0)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window -t @1\n"])

        harness.controller.pump(Data(
            ("%session-window-changed $42 @1\n"
                + responseBlock(commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window -t @0\n"])
    }

    func testUnzoomedPaneSelectionUsesOnlySelectPane() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneUnzoomedWindow,
            expectedPaneCount: 2
        )

        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)

        XCTAssertEqual(harness.recorder.takeStrings(), ["select-pane -Z -t %2\n"])
    }

    func testUnzoomedPaneSelectionDoesNotReplaceTerminal() async throws {
        let lifecycle = ControllerLifecycleRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneUnzoomedWindow,
            expectedPaneCount: 2,
            callbacks: lifecycle.callbacks
        )
        try await waitUntil("initial terminals were not handed off") {
            lifecycle.terminalPaneIDs.count == 2
        }
        let initialTerminalPaneIDs = lifecycle.terminalPaneIDs
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 2)
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()
        harness.controller.pump(Data(
            ("%window-pane-changed @1 %2\n"
                + responseBlock(commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)

        XCTAssertEqual(lifecycle.terminalPaneIDs, initialTerminalPaneIDs)
    }

    func testTopBottomRoundTripSendsOnlyTheSwitchesAndTheirRecaptures() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneSameColumnZoomedWindow,
            expectedPaneCount: 2
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestSelectPane(paneID: 1)
        await drain(harness.controller)

        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(1)])

        harness.controller.pump(Data(
            ("%window-pane-changed @0 %1\n"
                + responseBlock(commandNumber: &nextCommandNumber)
                + responseBlocks(count: Self.paneRecaptureMembers, commandNumber: &nextCommandNumber)).utf8
        ))
        await drain(harness.controller)

        harness.controller.requestSelectPane(paneID: 0)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.zoomedSwitch(0)])
    }

    func testClientSizePublishesOnlyDistinctViewportChanges() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        harness.controller.setClientSize(cols: 83, rows: 44)
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "the renderer reporting the already-submitted initial grid must do no work"
        )

        var nextCommandNumber = harness.nextCommandNumber
        harness.controller.setClientSize(cols: 83, rows: 40)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.clientResize(cols: 83, rows: 40)])

        harness.controller.setClientSize(cols: 100, rows: 40)
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "a resize waits for the reply to the one in flight"
        )

        harness.controller.pump(Data(
            responseBlocks(count: 3, commandNumber: &nextCommandNumber).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.clientResize(cols: 100, rows: 40)])
    }

    func testClientSizeBeforeStartBecomesLatestInitialGrid() async throws {
        let runtime = try GhosttyKitRuntime()
        let recorder = ControllerOutboundRecorder()
        let attaching = expectation(description: "controller started attaching")
        let controller = TmuxSessionController(
            callbacks: .init(
                onState: { state in
                    if state == .attaching { attaching.fulfill() }
                },
                onRequestFailed: { request in
                    XCTFail("unexpected request failure: \(request)")
                }
            )
        )
        addTeardownBlock {
            _ = runtime
            await withCheckedContinuation { continuation in
                controller.shutdown { continuation.resume() }
            }
        }
        controller.setOutboundSink { recorder.append($0) }
        controller.setClientSize(cols: 83, rows: 44, claimActiveViewport: true)
        controller.setClientSize(cols: 100, rows: 45, claimActiveViewport: true)
        await drain(controller)

        XCTAssertTrue(recorder.takeStrings().isEmpty)

        try await withCheckedThrowingContinuation { continuation in
            controller.start(initialSize: .init(cols: 83, rows: 44)) { result in
                continuation.resume(with: result)
            }
        }
        await fulfillment(of: [attaching], timeout: 1)
        controller.pump(Data(
            "%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8
        ))
        await drain(controller)

        XCTAssertEqual(
            recorder.takeStrings(),
            [
                "display-message -p '#{version}'\n"
                    + "refresh-client -C 100x45\n"
                    + "list-windows -F '#{session_id} #{window_id} #{window_active} "
                    + "#{pane_id} #{window_width} #{window_height} #{window_layout} "
                    + "#{window_visible_layout} #{window_name}'\n"
            ]
        )
    }

    func testClientSizeRevertPublishesEachDistinctSize() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        var nextCommandNumber = harness.nextCommandNumber
        harness.controller.setClientSize(cols: 100, rows: 40)
        harness.controller.setClientSize(cols: 83, rows: 44)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.clientResize(cols: 100, rows: 40)])

        // The newest size goes out once the resize in flight is answered.
        harness.controller.pump(Data(
            responseBlocks(count: 3, commandNumber: &nextCommandNumber).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.clientResize(cols: 83, rows: 44)])
    }

    func testActiveViewportClaimDoesNothingWhenWindowMatchesClientSize() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )

        harness.controller.claimActiveViewportIfNeeded()
        await drain(harness.controller)

        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testExplicitViewportReclaimRunsWhenTopologyStillMatches() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.reclaimActiveViewport()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window\n"])

        harness.controller.pump(Data(responseBlock(
            commandNumber: &nextCommandNumber
        ).utf8))
        await drain(harness.controller)

        harness.controller.reclaimActiveViewport()
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["select-window\n"],
            "a matching reclaim must not wait for a layout change that tmux will not emit"
        )
    }

    func testInputClaimsMismatchedActiveViewportBeforeSendingBytes() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        var nextCommandNumber = harness.nextCommandNumber
        let desktopLayout = "d4fd,189x49,0,0,0"
        harness.controller.pump(Data(
            "%layout-change @0 \(desktopLayout) \(desktopLayout) *\n".utf8
        ))
        await drain(harness.controller)

        // Another client resized the pane, so its terminal is recaptured.
        XCTAssertTrue(harness.controller.sendInput(paneID: 0, Data("a".utf8)))
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.paneRecapture(0), "select-window\nsend-keys -H -t %0 61\n"]
        )

        XCTAssertTrue(harness.controller.sendInput(paneID: 0, Data("b".utf8)))
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["send-keys -H -t %0 62\n"],
            "key repeat must not enqueue duplicate viewport claims"
        )

        harness.controller.pump(Data(
            responseBlocks(count: 5, commandNumber: &nextCommandNumber).utf8
        ))
        harness.controller.pump(Data(
            "%layout-change @0 \(desktopLayout) \(desktopLayout) *\n".utf8
        ))
        harness.controller.pump(Data(responseBlock(
            commandNumber: &nextCommandNumber
        ).utf8))
        await drain(harness.controller)

        XCTAssertTrue(harness.controller.sendInput(paneID: 0, Data("c".utf8)))
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["send-keys -H -t %0 63\n"],
            "a command reply must not settle the claim while the viewport still mismatches"
        )

        let voicemuxLayout = "b7dd,83x44,0,0,0"
        harness.controller.pump(Data(
            "%layout-change @0 \(voicemuxLayout) \(voicemuxLayout) *\n".utf8
        ))
        harness.controller.pump(Data(
            "%layout-change @0 \(desktopLayout) \(desktopLayout) *\n".utf8
        ))
        await drain(harness.controller)

        XCTAssertTrue(harness.controller.sendInput(paneID: 0, Data("d".utf8)))
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.paneRecapture(0), "select-window\nsend-keys -H -t %0 64\n"]
        )
    }

    func testSelectedViewportResizePublishesRefreshThenClaimInOneWrite() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )

        harness.controller.setClientSize(
            cols: 100,
            rows: 40,
            claimActiveViewport: true
        )
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.clientResize(cols: 100, rows: 40) + "select-window\n"]
        )
    }

    func testViewportClaimDoesNotRetargetWindowWhileSelectionReplyIsPending() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoSinglePaneWindows,
            expectedPaneCount: 2
        )

        harness.controller.requestSelectWindow(windowID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["select-window -t @1\n"])

        // Leave the selection reply and topology update pending during the resize.
        harness.controller.setClientSize(
            cols: 100,
            rows: 40,
            claimActiveViewport: true
        )
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.clientResize(cols: 100, rows: 40) + "select-window\n"]
        )
    }

    func testActiveViewportClaimPrecedesTopologyActionInOneWrite() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        let desktopLayout = "d4fd,189x49,0,0,0"
        harness.controller.pump(Data(
            "%layout-change @0 \(desktopLayout) \(desktopLayout) *\n".utf8
        ))
        await drain(harness.controller)

        harness.controller.requestNewWindow()
        await drain(harness.controller)

        // Another client resized the pane, so its terminal is recaptured.
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.paneRecapture(0), "select-window\nnew-window\n"]
        )
    }

    func testNewWindowAndSplitSendOnlyTheirTmuxMutations() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )

        harness.controller.requestSelectPane(paneID: 0)
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)

        harness.controller.requestNewWindow()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["new-window\n"])

        harness.controller.requestSplit(paneID: 0, direction: .right)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["split-window -h -t %0\n"])

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        harness.controller.requestSplit(paneID: 0, direction: .right)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["split-window -h -t %0 ; resize-pane -t @0 ; resize-pane -Z -t @0\n"]
        )
    }

    func testZoomingSplitWithoutAnOwnerIsNotReleased() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        harness.controller.requestSplit(paneID: 0, direction: .right)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["split-window -h -t %0 ; resize-pane -t @0 ; resize-pane -Z -t @0\n"]
        )

        harness.controller.pump(Data(responseBlocks(count: 3, commandNumber: &nextCommandNumber).utf8))
        harness.controller.requestReleaseZoom()
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testOwnedSplitThatCreatesTheZoomMarksItsWindow() async throws {
        let owner = Self.zoomOwner
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            zoomOwner: owner
        )
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.setZoomMultipaneWindowsByDefault(true)
        harness.controller.requestSplit(paneID: 0, direction: .right)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [
                "split-window -h -t %0 ; \(owner.claimCommand(windowID: 0)) ; resize-pane -t @0 ; "
                    + "resize-pane -Z -t @0 ; \(owner.readbackCommand(windowID: 0))\n",
            ]
        )

        harness.controller.pump(Data(
            (responseBlocks(count: 4, commandNumber: &nextCommandNumber)
                + responseBlock(commandNumber: &nextCommandNumber, body: "@0 1 \(owner.id)\n")).utf8
        ))
        harness.controller.requestReleaseZoom()
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), [Self.ensureUnzoomed(0, owner) + "\n"])
    }

    func testZoomedInactivePaneCloseBatchesDeleteAndRezoom() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )

        harness.controller.requestClosePane(paneID: 1)
        await drain(harness.controller)

        assertCommandWrite(
            harness.recorder.takeStrings(),
            command: "kill-pane -t %1 ; resize-pane -t @0 ; resize-pane -Z -t @0"
        )
    }

    func testZoomedActivePaneCloseUsesTmuxSelectedSuccessor() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.threePaneZoomedWindow,
            expectedPaneCount: 3
        )

        harness.controller.requestClosePane(paneID: 0)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["kill-pane -t %0 ; resize-pane -t @0 ; resize-pane -Z -t @0\n"]
        )

        let layout = "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}"
        harness.controller.pump(Data(
            ("%window-pane-changed @0 %1\n"
                + "%layout-change @0 \(layout) \(layout) *\n"
                + "%layout-change @0 \(layout) b7de,83x44,0,0,1 *Z\n").utf8
        ))
        await drain(harness.controller)

        // Closing the zoomed pane widened the other two, so both are
        // recaptured; no further tmux mutation is sent.
        XCTAssertEqual(
            harness.recorder.takeStrings().joined(),
            Self.paneRecapture(1) + Self.paneRecapture(2)
        )
    }

    func testZoomedTwoPaneCloseLeavesSinglePaneUnzoomed() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneSameColumnZoomedWindow,
            expectedPaneCount: 2
        )

        harness.controller.requestClosePane(paneID: 0)
        await drain(harness.controller)

        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["kill-pane -t %0 ; resize-pane -t @0 ; resize-pane -Z -t @0\n"]
        )
    }

    func testNormalPaneCloseWaitsForExpandedTopologyBeforeAnotherClose() async throws {
        let topologyRecorder = ControllerTopologyRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.twoPaneUnzoomedWindow,
            expectedPaneCount: 2,
            callbacks: .init(onTopology: { topologyRecorder.append($0) })
        )
        topologyRecorder.clear()
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestClosePane(paneID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["kill-pane -t %1\n"])

        harness.controller.pump(Data(responseBlock(commandNumber: &nextCommandNumber).utf8))
        await drain(harness.controller)
        harness.controller.requestClosePane(paneID: 2)
        await drain(harness.controller)
        XCTAssertTrue(
            harness.recorder.takeStrings().isEmpty,
            "another close must wait for authoritative topology after a successful mutation"
        )

        let expandedLayout = "b7df,83x44,0,0,2"
        harness.controller.pump(Data(
            "%layout-change @1 \(expandedLayout) \(expandedLayout) *\n".utf8
        ))
        await drain(harness.controller)

        let topology = try XCTUnwrap(topologyRecorder.latest)
        let pane = try XCTUnwrap(topology.panes.first)
        XCTAssertEqual(topology.panes.count, 1)
        XCTAssertEqual(pane.id, 2)
        XCTAssertEqual(pane.x, 0)
        XCTAssertEqual(pane.y, 0)
        XCTAssertEqual(pane.width, 83)
        XCTAssertEqual(pane.height, 44)

        harness.controller.requestClosePane(paneID: 2)
        await drain(harness.controller)

        // Pane 2 took the closed pane's space, so its terminal was
        // recaptured before the close went out.
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            [Self.paneRecapture(2), "kill-pane -t %2\n"]
        )
    }

    func testWindowCloseWaitsForAuthoritativeRemovalBeforeAnotherClose() async throws {
        let topologyRecorder = ControllerTopologyRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.twoSinglePaneWindows,
            expectedPaneCount: 2,
            callbacks: .init(onTopology: { topologyRecorder.append($0) })
        )
        topologyRecorder.clear()
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestCloseWindow(windowID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["kill-window -t @1\n"])

        harness.controller.pump(Data(responseBlock(commandNumber: &nextCommandNumber).utf8))
        await drain(harness.controller)
        harness.controller.requestCloseWindow(windowID: 0)
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)

        harness.controller.pump(Data("%unlinked-window-close @1\n".utf8))
        await drain(harness.controller)
        let topology = try XCTUnwrap(topologyRecorder.latest)
        XCTAssertEqual(topology.windows.map(\.id), [0])

        harness.controller.requestCloseWindow(windowID: 0)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["kill-window -t @0\n"])
    }

    /// tmux 3.8 answers `move-window -d` with `%window-add` and then `%window-close` for the moved window, which it
    /// still has: the close is for another link, not this session's. The window stays, under its new number.
    func testAMovedWindowsAddAndCloseKeepTheWindow() async throws {
        let topologyRecorder = ControllerTopologyRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.twoSinglePaneWindows,
            expectedPaneCount: 2,
            callbacks: .init(onTopology: { topologyRecorder.append($0) })
        )
        topologyRecorder.clear()
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.requestMoveWindow(windowID: 1, toIndex: 5)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["move-window -d -s @1 -t :5\n"])

        // The exchange tmux 3.8 sent, in order: the notifications, then the move's reply.
        harness.controller.pump(Data((
            "%window-add @1\n%session-window-changed $42 @0\n%window-close @1\n"
                + responseBlock(commandNumber: &nextCommandNumber)
        ).utf8))
        await drain(harness.controller)
        XCTAssertFalse(
            topologyRecorder.all.contains { !$0.windows.map(\.id).contains(1) },
            "the moved window left the topology"
        )

        // The add asks for the windows again; tmux still lists both.
        let relist = harness.recorder.takeStrings().joined()
        XCTAssertTrue(relist.contains("list-windows"), relist)
        harness.controller.pump(Data(
            responseBlock(commandNumber: &nextCommandNumber, body: Self.twoSinglePaneWindows).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(topologyRecorder.latest?.windows.map(\.id) ?? [0, 1], [0, 1])
        XCTAssertFalse(topologyRecorder.all.contains { !$0.windows.map(\.id).contains(1) })
    }

    /// tmux 3.8 tells a window of this session closing with `%window-close`, which GhosttyKit's client leaves alone:
    /// the windows are listed again, and the closed one leaves the topology. A close of its last pane is told the
    /// same way, and so is a close by another client.
    func testAClosedWindowIsListedAgainAndLeavesTheTopology() async throws {
        for byPane in [false, true] {
            let topologyRecorder = ControllerTopologyRecorder()
            let harness = try await readyController(
                listWindowsBody: Self.twoSinglePaneWindows,
                expectedPaneCount: 2,
                callbacks: .init(onTopology: { topologyRecorder.append($0) })
            )
            topologyRecorder.clear()
            var nextCommandNumber = harness.nextCommandNumber

            if byPane {
                harness.controller.requestClosePane(paneID: 1)
            } else {
                harness.controller.requestCloseWindow(windowID: 1)
            }
            await drain(harness.controller)
            XCTAssertEqual(harness.recorder.takeStrings(), [byPane ? "kill-pane -t %1\n" : "kill-window -t @1\n"])

            harness.controller.pump(Data(
                ("%window-close @1\n" + responseBlock(commandNumber: &nextCommandNumber)).utf8
            ))
            await drain(harness.controller)
            let relist = harness.recorder.takeStrings().joined()
            XCTAssertTrue(relist.hasPrefix("list-windows "), "byPane=\(byPane): \(relist)")

            harness.controller.pump(Data(
                responseBlock(commandNumber: &nextCommandNumber, body: Self.firstSinglePaneWindow).utf8
            ))
            await drain(harness.controller)
            XCTAssertEqual(topologyRecorder.latest?.windows.map(\.id), [0], "byPane=\(byPane)")

            // The close has settled, so the next one goes out.
            harness.controller.requestCloseWindow(windowID: 0)
            await drain(harness.controller)
            XCTAssertEqual(harness.recorder.takeStrings(), ["kill-window -t @0\n"], "byPane=\(byPane)")
            await shutDown(harness.controller)
        }
    }

    /// The active window closing: tmux makes the other window active, then closes it.
    func testTheActiveWindowClosingLeavesTheTopology() async throws {
        let topologyRecorder = ControllerTopologyRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.twoSinglePaneWindows,
            expectedPaneCount: 2,
            callbacks: .init(onTopology: { topologyRecorder.append($0) })
        )
        topologyRecorder.clear()
        var nextCommandNumber = harness.nextCommandNumber

        harness.controller.pump(Data("%session-window-changed $42 @1\n%window-close @0\n".utf8))
        await drain(harness.controller)
        let relist = harness.recorder.takeStrings().joined()
        XCTAssertTrue(relist.contains("list-windows "), relist)
        harness.controller.pump(Data(
            responseBlock(commandNumber: &nextCommandNumber, body: Self.secondSinglePaneWindowActive).utf8
        ))
        await drain(harness.controller)
        XCTAssertEqual(topologyRecorder.latest?.windows.map(\.id), [1])
        XCTAssertEqual(topologyRecorder.latest?.activeWindowID, 1)
    }

    /// A close read inside a command's reply, or before its line ends, is listed again only once the stream is
    /// at a line's start outside a reply, where tmux could have written a line.
    func testAWindowCloseIsListedAgainOnlyBetweenTmuxsLines() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.twoSinglePaneWindows,
            expectedPaneCount: 2
        )
        let number = harness.nextCommandNumber
        harness.controller.requestCloseWindow(windowID: 1)
        await drain(harness.controller)
        XCTAssertEqual(harness.recorder.takeStrings(), ["kill-window -t @1\n"])

        harness.controller.pump(Data("%window-clo".utf8))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)

        // The kill's reply starts as the close's line ends.
        harness.controller.pump(Data("se @1\n%begin \(number) \(number) 1\n".utf8))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty, "a line went in inside a reply")

        harness.controller.pump(Data("%end \(number) \(number) 1\n".utf8))
        await drain(harness.controller)
        let relist = harness.recorder.takeStrings().joined()
        XCTAssertTrue(relist.hasPrefix("list-windows "), relist)
    }

    func testZoomDuringInitialHydrationDoesNotQueueExtraCommands() async throws {
        let harness = try await hydratingController(
            listWindowsBody: Self.twoPaneUnzoomedWindow,
            expectedPaneCount: 2
        )

        harness.controller.requestSetPaneZoomed(paneID: 1, zoomed: true)
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["resize-pane -t %1 ; resize-pane -Z -t %1\n"]
        )

        let hydrationEnd = harness.firstHydrationCommandNumber + harness.hydrationCommandCount
        let hydration = (harness.firstHydrationCommandNumber..<hydrationEnd)
            .map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }
            .joined()
        harness.controller.pump(Data(hydration.utf8))
        await drain(harness.controller)

        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    func testDetachedRequestReportsImmediateFailure() async throws {
        let recorder = RequestFailureRecorder()
        let controller = TmuxSessionController(
            callbacks: .init(onRequestFailed: { request in
                Task { await recorder.append(request) }
            })
        )

        controller.requestCopyMode(paneID: 1)

        try await waitUntil("detached request failure was not reported") {
            await recorder.requests().contains(.copyMode)
        }
        await shutDown(controller)
    }

    func testDetachedInputSubmissionReturnsImmediatelyThenReportsFailure() async {
        let failureReported = expectation(description: "input failure reported")
        let controller = TmuxSessionController(
            callbacks: .init(onRequestFailed: { request in
                XCTAssertEqual(request, .sendInput)
                failureReported.fulfill()
            })
        )

        XCTAssertTrue(controller.sendInput(paneID: 1, Data([0x61])))
        await fulfillment(of: [failureReported], timeout: 1)
        await shutDown(controller)
    }

    func testInputSubmissionDoesNotWaitForEarlierWriterQueueWork() async {
        let failureReported = expectation(description: "input failure reported")
        let controller = TmuxSessionController(
            callbacks: .init(onRequestFailed: { request in
                XCTAssertEqual(request, .sendInput)
                failureReported.fulfill()
            })
        )
        let blockerStarted = DispatchSemaphore(value: 0)
        let releaseBlocker = DispatchSemaphore(value: 0)
        controller.queue.async {
            blockerStarted.signal()
            releaseBlocker.wait()
        }
        XCTAssertEqual(blockerStarted.wait(timeout: .now() + 1), .success)

        let clock = ContinuousClock()
        let startedAt = clock.now
        XCTAssertTrue(controller.sendInput(paneID: 1, Data([0x61])))
        XCTAssertLessThan(startedAt.duration(to: clock.now), .milliseconds(25))

        releaseBlocker.signal()
        await fulfillment(of: [failureReported], timeout: 1)
        await shutDown(controller)
    }

    func testTrackedInputCompletesForItsExactTmuxResponse() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        let completed = expectation(description: "tracked input completed")

        XCTAssertTrue(harness.controller.sendTrackedInput(
            paneID: 0,
            Data("message".utf8),
            completion: { succeeded in
                XCTAssertTrue(succeeded)
                completed.fulfill()
            }
        ))
        await drain(harness.controller)
        XCTAssertEqual(
            harness.recorder.takeStrings(),
            ["send-keys -H -t %0 6d 65 73 73 61 67 65\n"]
        )

        let commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data(
            ("%begin \(commandNumber) \(commandNumber) 1\n"
                + "%end \(commandNumber) \(commandNumber) 1\n").utf8
        ))
        await fulfillment(of: [completed], timeout: 1)
    }

    /// A paste goes through a tmux buffer of this client's own. tmux answers every command of it,
    /// and only the paste's own reply completes it: tmux has then run the paste.
    func testPasteGoesThroughATmuxBufferAndCompletesWithThePaste() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )
        let completions = PasteCompletionRecorder()

        XCTAssertTrue(harness.controller.sendPaste(
            paneID: 0,
            "paste \"$HOME\"\n🙂",
            completion: { completions.append($0) }
        ))
        await drain(harness.controller)
        let commands = harness.recorder.takeStrings().joined().split(separator: "\n").map(String.init)
        XCTAssertEqual(commands.count, 4)
        let buffer = try XCTUnwrap(commands.dropFirst().first?.split(separator: " ").dropFirst(2).first.map(String.init))
        XCTAssertTrue(buffer.hasPrefix("remux-paste-"), buffer)
        XCTAssertEqual(commands[0], "copy-mode -q -t %0")
        XCTAssertEqual(commands[1], "set-buffer -b \(buffer) -- \"paste \\042\\044HOME\\042\\012🙂\"")
        XCTAssertTrue(commands[2].contains(" 'paste-buffer -p -b \(buffer) -t %0' "), commands[2])
        XCTAssertEqual(commands[3], "delete-buffer -b \(buffer)")

        // Leaving the mode and setting the buffer are answered first.
        var commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data(responseBlocks(count: 2, commandNumber: &commandNumber).utf8))
        await drain(harness.controller)
        XCTAssertEqual(completions.results, [])

        harness.controller.pump(Data(responseBlock(commandNumber: &commandNumber).utf8))
        await drain(harness.controller)
        XCTAssertEqual(completions.results, [true])

        // Deleting the buffer completes nothing more.
        harness.controller.pump(Data(responseBlock(commandNumber: &commandNumber).utf8))
        await drain(harness.controller)
        XCTAssertEqual(completions.results, [true])
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    /// When tmux refuses a paste, the paste fails, the failure is reported once, and what tmux
    /// answers next still belongs to the next command.
    func testPasteTmuxRefusesFailsOnce() async throws {
        let failures = RequestFailureRecorder()
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: .init(onRequestFailed: { request in
                Task { await failures.append(request) }
            })
        )
        let completions = PasteCompletionRecorder()

        XCTAssertTrue(harness.controller.sendPaste(
            paneID: 0,
            "text",
            completion: { completions.append($0) }
        ))
        let tracked = expectation(description: "the input after the paste completed")
        XCTAssertTrue(harness.controller.sendTrackedInput(
            paneID: 0,
            Data([0x0D]),
            completion: { succeeded in
                XCTAssertTrue(succeeded)
                tracked.fulfill()
            }
        ))
        await drain(harness.controller)
        _ = harness.recorder.takeStrings()

        // Leaving the mode, setting the buffer, the paste (refused), deleting the buffer, the input.
        var commandNumber = harness.nextCommandNumber
        harness.controller.pump(Data((
            responseBlocks(count: 2, commandNumber: &commandNumber)
                + errorBlock(commandNumber: &commandNumber, body: "refused")
                + responseBlocks(count: 2, commandNumber: &commandNumber)
        ).utf8))
        await fulfillment(of: [tracked], timeout: 1)

        XCTAssertEqual(completions.results, [false])
        try await waitUntil("the failed paste was not reported") {
            await failures.requests() == [.sendInput]
        }
        try await Task.sleep(for: .milliseconds(50))
        let reported = await failures.requests()
        XCTAssertEqual(reported, [.sendInput], "one failed paste is one failure")
    }

    func testAnEmptyPasteSendsNothing() async throws {
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1
        )

        XCTAssertFalse(harness.controller.sendPaste(paneID: 0, "", completion: { _ in
            XCTFail("an empty paste has nothing to complete")
        }))
        await drain(harness.controller)
        XCTAssertTrue(harness.recorder.takeStrings().isEmpty)
    }

    // MARK: Render holds

    /// A program's synchronized output holds its pane's drawing. One that never ends its hold has it ended after the
    /// timeout, and the pane is woken without any more output; output after that holds nothing.
    func testARenderHoldThatNeverEndsEndsAfterTheTimeout() async throws {
        let wakes = PaneWakeCounter()
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: wakes.callbacks,
            renderHoldTimeout: .milliseconds(200)
        )

        harness.controller.pump(Data("%output %0 \\033[?2026hframe\n".utf8))
        try await waitUntil("the held output didn't reach the pane") { wakes.count == 1 }
        try await waitUntil("the hold didn't time out") { wakes.count == 2 }

        harness.controller.pump(Data("%output %0 more\n".utf8))
        try await waitUntil("the output didn't reach the pane") { wakes.count == 3 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(wakes.count, 3)
    }

    /// Ink's longest reprints fit in the timeout: a program's synchronized output is cut off after 2.5 s.
    func testTheRenderHoldTimeoutIsTwoAndAHalfSeconds() {
        XCTAssertEqual(TmuxSessionController.defaultRenderHoldTimeout, .milliseconds(2500))
    }

    /// A hold that times out reaches main, with the instant it was ended, before the pane is woken to draw what the
    /// hold kept back, so the pane can hold its frame over the rest of the update. It is reported once; a reset the
    /// output sends after the timeout ends nothing more.
    func testARenderHoldThatTimesOutIsReportedBeforeItsWake() async throws {
        let wakes = PaneWakeCounter()
        let timeouts = RenderHoldTimeoutRecorder()
        var callbacks = wakes.callbacks
        callbacks.onPaneRenderHoldTimedOut = { paneID, endedAt, blockBegan in
            MainActor.assumeIsolated { timeouts.append(paneID, endedAt: endedAt, blockBegan: blockBegan, wakes: wakes.count) }
        }
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: callbacks,
            renderHoldTimeout: .milliseconds(200)
        )

        let fed = ContinuousClock.now
        harness.controller.pump(Data("%output %0 \\033[?2026hframe\n".utf8))
        try await waitUntil("the held output didn't reach the pane") { wakes.count == 1 }
        try await waitUntil("the hold didn't time out") { wakes.count == 2 }
        XCTAssertEqual(timeouts.panes, [0])
        XCTAssertEqual(timeouts.wakesBefore, [1], "the timeout reached main after the pane's wake")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(timeouts.endedAt.first) - fed, .milliseconds(200))
        // The block's begin comes with it: when the controller first saw the hold, 200 ms (the timeout) before.
        let began = try XCTUnwrap(timeouts.blockBegan.first)
        XCTAssertGreaterThanOrEqual(began, fed)
        let held = try XCTUnwrap(timeouts.endedAt.first) - began
        XCTAssertGreaterThanOrEqual(held, .milliseconds(195))
        XCTAssertLessThan(held, .milliseconds(400))

        harness.controller.pump(Data("%output %0 rest\\033[?2026l\n".utf8))
        try await waitUntil("the output didn't reach the pane") { wakes.count == 3 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(timeouts.panes, [0])
    }

    /// Each synchronized update the output ends reaches main once: one ended by a later output, and one begun and
    /// ended within one. Output in no update ends none, and an update the timeout ended isn't ended again by the reset
    /// that comes after it, which is no end of the reprint.
    func testEachUpdateTheOutputEndsIsReportedOnce() async throws {
        let wakes = PaneWakeCounter()
        let ends = RenderHoldEndRecorder()
        var callbacks = wakes.callbacks
        callbacks.onPaneRenderHoldEnded = { paneID, _ in MainActor.assumeIsolated { ends.append(paneID) } }
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: callbacks,
            renderHoldTimeout: .milliseconds(200)
        )

        harness.controller.pump(Data("%output %0 \\033[?2026hA\n".utf8))
        harness.controller.pump(Data("%output %0 plain\n".utf8))
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(ends.panes, [], "the update hasn't ended")
        harness.controller.pump(Data("%output %0 B\\033[?2026l\n".utf8))
        harness.controller.pump(Data("%output %0 \\033[?2026hC\\033[?2026l\n".utf8))
        harness.controller.pump(Data("%output %0 plain\n".utf8))
        try await waitUntil("the updates' ends didn't reach main") { ends.panes.count == 2 }

        harness.controller.pump(Data("%output %0 \\033[?2026hD\n".utf8))
        try await Task.sleep(for: .milliseconds(400))
        harness.controller.pump(Data("%output %0 E\\033[?2026l\n".utf8))
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(ends.panes, [0, 0])
    }

    /// An update's end reaches main after the change of the output that ends it, so the pane counts that output
    /// before it hears the update ended.
    func testAnUpdatesEndReachesMainAfterItsChange() async throws {
        let wakes = PaneWakeCounter()
        let ends = RenderHoldEndRecorder()
        var callbacks = wakes.callbacks
        callbacks.onPaneRenderHoldEnded = { paneID, _ in
            MainActor.assumeIsolated { ends.append(paneID, wakes: wakes.count) }
        }
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: callbacks
        )
        // A display frame after any change before, so this one goes to main at once.
        try await Task.sleep(for: .milliseconds(50))
        let before = wakes.count

        harness.controller.pump(Data("%output %0 \\033[?2026h\\033[2J\\033[3J\\033[Hframe\\033[?2026l\n".utf8))
        try await waitUntil("the update's end didn't reach main") { ends.panes.count == 1 }
        XCTAssertEqual(ends.wakesBefore, [before + 1], "the end reached main before the output's change")
    }

    /// A hold the output ends, later or within the same output, leaves nothing to time out.
    func testARenderHoldTheOutputEndsWakesNothingMore() async throws {
        let wakes = PaneWakeCounter()
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: wakes.callbacks,
            renderHoldTimeout: .milliseconds(200)
        )

        harness.controller.pump(Data("%output %0 \\033[?2026hA\n".utf8))
        harness.controller.pump(Data("%output %0 B\\033[?2026l\n".utf8))
        harness.controller.pump(Data("%output %0 \\033[?2026hC\\033[?2026l\n".utf8))
        await drain(harness.controller)
        // The three changes reach the pane in one or two wakes (`TmuxPaneChangeCoalescer`); a timeout would add one.
        try await waitUntil("the output didn't reach the pane") { wakes.count >= 1 }
        try await Task.sleep(for: .milliseconds(100))
        let wakesFromOutput = wakes.count
        XCTAssertLessThanOrEqual(wakesFromOutput, 3)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(wakes.count, wakesFromOutput)
    }

    /// Each hold restarts the timeout, so a program that draws every frame inside a hold, faster than the timeout,
    /// isn't cut off; the last hold times out once its output stops.
    func testEachNewRenderHoldRestartsTheTimeout() async throws {
        let wakes = PaneWakeCounter()
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: wakes.callbacks
        )

        harness.controller.pump(Data("%output %0 \\033[?2026hF\n".utf8))
        for frame in 1...6 {
            try await Task.sleep(for: .milliseconds(250))
            harness.controller.pump(Data("%output %0 \\033[?2026l\\033[?2026hF\(frame)\n".utf8))
        }
        await drain(harness.controller)
        try await Task.sleep(for: .milliseconds(100))
        // One wake per frame, none from a timeout while the frames came.
        XCTAssertEqual(wakes.count, 7)
        try await waitUntil("the last hold didn't time out", timeout: .seconds(4)) { wakes.count == 8 }
    }

    /// A hold pending when the session shuts down is dropped with it.
    func testAPendingRenderHoldEndsWithTheSession() async throws {
        let wakes = PaneWakeCounter()
        let harness = try await readyController(
            listWindowsBody: Self.onePaneWindow,
            expectedPaneCount: 1,
            callbacks: wakes.callbacks,
            renderHoldTimeout: .milliseconds(200)
        )

        harness.controller.pump(Data("%output %0 \\033[?2026hframe\n".utf8))
        try await waitUntil("the held output didn't reach the pane") { wakes.count == 1 }
        await shutDown(harness.controller)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(wakes.count, 1)
    }

    private static let splitTargetWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "b7dd,83x44,0,0,0",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    ) + windowRecord(
        id: 1,
        active: false,
        paneID: 1,
        layout: "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}",
        visibleLayout: "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}",
        name: "window-1"
    )

    private static let twoSinglePaneWindows = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "b7dd,83x44,0,0,0",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    ) + windowRecord(
        id: 1,
        active: false,
        paneID: 1,
        layout: "b7de,83x44,0,0,1",
        visibleLayout: "b7de,83x44,0,0,1",
        name: "window-1"
    )

    /// `twoSinglePaneWindows` without its second window.
    private static let firstSinglePaneWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "b7dd,83x44,0,0,0",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )

    /// `twoSinglePaneWindows`' second window, alone and active.
    private static let secondSinglePaneWindowActive = windowRecord(
        id: 1,
        active: true,
        paneID: 1,
        layout: "b7de,83x44,0,0,1",
        visibleLayout: "b7de,83x44,0,0,1",
        name: "window-1"
    )

    private static let zoomedSourceAndTargetWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    ) + windowRecord(
        id: 1,
        active: false,
        paneID: 2,
        layout: "b7df,83x44,0,0,2",
        visibleLayout: "b7df,83x44,0,0,2",
        name: "window-1"
    )

    private static let twoZoomedWindows = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    ) + windowRecord(
        id: 1,
        active: false,
        paneID: 2,
        layout: "4084,83x44,0,0[83x22,0,0,2,83x21,0,23,3]",
        visibleLayout: "b7df,83x44,0,0,2",
        name: "window-1"
    )

    private static let twoUnzoomedWindows = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]",
        visibleLayout: "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]",
        name: "window-0"
    ) + windowRecord(
        id: 1,
        active: false,
        paneID: 2,
        layout: "4084,83x44,0,0[83x22,0,0,2,83x21,0,23,3]",
        visibleLayout: "4084,83x44,0,0[83x22,0,0,2,83x21,0,23,3]",
        name: "window-1"
    )

    private static let zoomOwner = TmuxZoomOwner(
        serverID: UUID(uuidString: "0D9F2A6C-5E1B-4C07-9A3D-8B6E2F4C1A75")!
    )

    private static func ensureZoomed(_ windowID: TmuxWindowID, _ owner: TmuxZoomOwner) -> String {
        "\(owner.claimCommand(windowID: windowID)) ; resize-pane -t @\(windowID.rawValue) ; "
            + "resize-pane -Z -t @\(windowID.rawValue) ; \(owner.readbackCommand(windowID: windowID))"
    }

    private static func ensureUnzoomed(_ windowID: TmuxWindowID, _ owner: TmuxZoomOwner) -> String {
        "resize-pane -t @\(windowID.rawValue) ; \(owner.forgetCommand(windowID: windowID)) ; "
            + owner.readbackCommand(windowID: windowID)
    }

    private static let onePaneWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "b7dd,83x44,0,0,0",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )

    private static let twoPaneUnzoomedWindow = windowRecord(
        id: 1,
        active: true,
        paneID: 1,
        layout: "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}",
        visibleLayout: "9c1f,83x44,0,0{41x44,0,0,1,41x44,42,0,2}",
        name: "window-1"
    )

    private static let twoPaneSameColumnZoomedWindow = windowRecord(
        id: 0,
        active: true,
        paneID: 0,
        layout: "607b,83x44,0,0[83x22,0,0,0,83x21,0,23,1]",
        visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )
}

/// Counts the controller's wakes of the active pane 0, delivered on the main queue.
@MainActor
private final class PaneWakeCounter {
    private(set) var count = 0

    var callbacks: TmuxSessionController.Callbacks {
        var callbacks = TmuxSessionController.Callbacks()
        callbacks.onActivePaneChanged = { [self] paneID in
            MainActor.assumeIsolated {
                if paneID == 0 { count += 1 }
            }
        }
        return callbacks
    }
}

@MainActor
private final class RenderHoldEndRecorder {
    private(set) var panes: [TmuxPaneID] = []
    /// The pane's wakes counted when each end reached main.
    private(set) var wakesBefore: [Int] = []

    func append(_ paneID: TmuxPaneID, wakes: Int = 0) {
        panes.append(paneID)
        wakesBefore.append(wakes)
    }
}

@MainActor
private final class RenderHoldTimeoutRecorder {
    private(set) var panes: [TmuxPaneID] = []
    private(set) var endedAt: [ContinuousClock.Instant] = []
    private(set) var blockBegan: [ContinuousClock.Instant] = []
    /// The pane's wakes counted when each timeout reached main.
    private(set) var wakesBefore: [Int] = []

    func append(
        _ paneID: TmuxPaneID, endedAt instant: ContinuousClock.Instant, blockBegan began: ContinuousClock.Instant,
        wakes: Int
    ) {
        panes.append(paneID)
        endedAt.append(instant)
        blockBegan.append(began)
        wakesBefore.append(wakes)
    }
}

private actor RequestFailureRecorder {
    private var recordedRequests: [TmuxSessionController.Request] = []

    func append(_ request: TmuxSessionController.Request) {
        recordedRequests.append(request)
    }

    func requests() -> [TmuxSessionController.Request] {
        recordedRequests
    }
}

private final class PasteCompletionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []

    func append(_ succeeded: Bool) {
        lock.withLock { recorded.append(succeeded) }
    }

    var results: [Bool] {
        lock.withLock { recorded }
    }
}

private final class ControllerLifecycleRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var terminals: [TmuxSessionController.RetainedPaneTerminal] = []

    var callbacks: TmuxSessionController.Callbacks {
        .init(
            onPaneTerminal: { [self] terminal in
                lock.withLock { terminals.append(terminal) }
            }
        )
    }

    var terminalPaneIDs: [TmuxPaneID] {
        lock.withLock { terminals.map(\.paneID).sorted() }
    }
}

private final class ControllerTopologyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [TmuxSessionController.TopologySnapshot] = []

    func append(_ snapshot: TmuxSessionController.TopologySnapshot) {
        lock.withLock { snapshots.append(snapshot) }
    }

    func clear() {
        lock.withLock { snapshots.removeAll() }
    }

    var latest: TmuxSessionController.TopologySnapshot? {
        lock.withLock { snapshots.last }
    }

    var all: [TmuxSessionController.TopologySnapshot] {
        lock.withLock { snapshots }
    }
}
