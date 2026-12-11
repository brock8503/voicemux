import GhosttyKit
import XCTest
import UIKit

@testable import VoiceMux

@MainActor
final class TmuxTerminalSessionShutdownDrainTests: XCTestCase {
    func testRetainedTerminalHandoffPromotesHydratingPaneToLive() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.handleTopology(snapshot(phase: .hydrating))

        XCTAssertTrue(session.livePaneIDs.isEmpty)
        session.handlePaneTerminalForTesting(10)
        XCTAssertEqual(session.livePaneIDs, [10])

        session.handlePaneRemovedForTesting(10)
        XCTAssertTrue(session.livePaneIDs.isEmpty)
        await session.shutdown()
    }

    func testRetainedTerminalHandoffForUnknownPaneIsIgnored() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.handleTopology(snapshot(phase: .hydrating))

        session.handlePaneTerminalForTesting(99)

        XCTAssertTrue(session.livePaneIDs.isEmpty)
        await session.shutdown()
    }

    func testLiveTopologySeedsPickerEligibilityWithoutHandoff() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)

        session.handleTopology(snapshot(phase: .live))

        XCTAssertEqual(session.livePaneIDs, [10])
        await session.shutdown()
    }

    func testTopologyRemovalReconcilesLivePaneSet() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.handleTopology(snapshot(phase: .live))

        session.handleTopology(emptySnapshot())

        XCTAssertTrue(session.livePaneIDs.isEmpty)
        await session.shutdown()
    }

    /// NotificationCenter holds a block observer until it is removed: a closed session must remove its overscan
    /// observers, or each one leaves them, and what they hold, for as long as the app runs.
    func testShutdownRemovesTheOverscanObservers() async throws {
        let runtime = try GhosttyKitRuntime()
        var session: TmuxTerminalSession? = makeSession(runtime: runtime)
        weak var bottom = session?.bottomOverscanObserver as AnyObject?
        weak var top = session?.topOverscanObserver as AnyObject?
        XCTAssertNotNil(bottom)
        XCTAssertNotNil(top)

        await session?.shutdown()
        session = nil

        XCTAssertNil(bottom, "NotificationCenter still holds the bottom overscan observer")
        XCTAssertNil(top, "NotificationCenter still holds the top overscan observer")
        withExtendedLifetime(runtime) {}
    }

    func testShutdownCompletesWithoutNativePaneHandoff() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.handleTopology(snapshot(phase: .hydrating))

        await session.shutdown()

        XCTAssertTrue(session.livePaneIDs.isEmpty)
    }

    func testInitialRetainFailureWithoutSurfaceIsRepairableAndPaneScoped() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = makeSession(runtime: runtime)
        session.handleTopology(twoPaneSnapshot(activePaneID: 10))
        session.handleStateForTesting(.ready)
        XCTAssertEqual(session.presentation(for: 10), .pending)

        session.handleRendererFailureForTesting(11)
        XCTAssertEqual(session.presentation(for: 10), .pending)
        session.handleTopology(twoPaneSnapshot(activePaneID: 11))
        guard case .failed(let reason) = session.presentation(for: 11) else {
            return XCTFail("selected missing surface must expose repair")
        }
        XCTAssertEqual(reason.kind, .runtime)
        session.handlePaneRemovedForTesting(11)
        XCTAssertEqual(session.presentation(for: 11), .pending)
        await session.shutdown()
    }

    func testCreationFailureKeepsHandoffOwnedUntilReportedAndDoesNotRetryOnTopology() async throws {
        let runtime = try GhosttyKitRuntime()
        var complete: (@MainActor (Result<TmuxPaneSurface, TerminalPaneRenderer.CreateError>) -> Void)?
        weak var handedOff: TmuxSessionController.RetainedPaneTerminal?
        var creations = 0
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { _, _, terminal, _, _, _, _, completion in
                creations += 1
                handedOff = terminal
                complete = completion
            }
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
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        // Protocol success and topology alone are not presentation success.
        XCTAssertEqual(session.state, .ready)
        XCTAssertEqual(session.presentation(for: 0), .pending)
        let hydration = (5...9).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        await drain(session.controller)
        XCTAssertEqual(creations, 1)
        XCTAssertNotNil(handedOff, "session must own the terminal during asynchronous creation")
        XCTAssertEqual(session.creatingPaneIDsForTesting, [0])
        session.handleTopology(try XCTUnwrap(session.topology))
        XCTAssertEqual(creations, 1)
        XCTAssertNotNil(handedOff, "reconciliation during creation must not consume pending ownership")
        complete?(.failure(.registrationFailed(TmuxSessionController.SurfaceRegistrationError.paneUnknown)))
        complete = nil
        XCTAssertNil(handedOff, "reported terminal failure releases the pending ownership")
        guard case .failed = session.presentation(for: 0) else {
            return XCTFail("initial registration failure must expose repair")
        }
        session.handleTopology(try XCTUnwrap(session.topology))
        session.updateViewportMeasurement(measurement)
        XCTAssertEqual(creations, 1, "ordinary topology/output must not create unbounded retries")
        XCTAssertTrue(session.creatingPaneIDsForTesting.isEmpty)
        await session.shutdown()
    }

    func testBlankFrameRequiresAttachmentAndReplacementTimeoutPreservesRecoveryImage() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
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
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        let hydration = (5...9).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
        let surface = try XCTUnwrap(session.surfacesByPaneID[0])
        let managed = surface.screenSurface(id: UUID())
        XCTAssertEqual(surface.renderer.presentation, .pending, "an unattached renderer is not ready")

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(surface.renderer.view)
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where surface.renderer.presentation != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(surface.renderer.presentation, .ready, "empty terminal contents still publish a valid frame")
        surface.renderer.view.removeFromSuperview()
        XCTAssertEqual(surface.renderer.presentation, .pending, "detachment invalidates readiness even after a frame")
        viewController.view.addSubview(surface.renderer.view)
        XCTAssertEqual(surface.renderer.presentation, .ready)
        let metrics = try XCTUnwrap(measurement.displayMetrics(columns: 83, rows: 44))
        let recovered = await withCheckedContinuation { continuation in
            surface.renderer.replaceRenderer(
                baseConfig: runtime.makeTmuxBaseSurfaceConfig(), metrics: metrics, theme: .voicemuxDark
            ) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(recovered, .replaced, "expected \(metrics), actual \(managed.controlSurface.currentSize())")
        XCTAssertEqual(surface.renderer.presentation, .ready)
        XCTAssertTrue(managed.rendererIsAvailable)
        XCTAssertNil(managed.rendererRecoverySnapshot)

        surface.renderer.firstFrameTimeouts = Self.shortFirstFrameTimeouts
        surface.renderer.suppressReplacementPublicationForTesting = true
        var recoveryImage: CGImage?
        let result = await withCheckedContinuation { continuation in
            surface.renderer.replaceRenderer(
                baseConfig: runtime.makeTmuxBaseSurfaceConfig(), metrics: metrics, theme: .voicemuxDark
            ) { continuation.resume(returning: $0) }
            recoveryImage = managed.rendererRecoverySnapshot
        }
        XCTAssertEqual(result, .failed, "a replacement without a frame must not succeed")
        XCTAssertFalse(managed.rendererIsAvailable)
        XCTAssertNotNil(managed.rendererRecoverySnapshot, "retain the last known frame until repair succeeds")
        XCTAssertTrue(managed.rendererRecoverySnapshot === recoveryImage,
                      "a timed-out replacement must preserve the original recovery image")
        XCTAssertNotEqual(surface.renderer.presentation, .ready)
        await session.shutdown()
    }

    /// A screen kept for a reconnect is scrolled while its connection is down; Ghostty draws nothing for a
    /// surface that isn't visible, so the kept panes must stay visible after the detach.
    func testKeptScreenStaysVisibleAfterItsConnectionDetaches() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertTrue(managed.isVisible)

        fixture.session.handleStateForTesting(.detached(.transportClosed))
        XCTAssertFalse(managed.isVisible, "a plain detach stops drawing")

        fixture.session.keepPresentingForKeptScreen()
        XCTAssertTrue(managed.isVisible, "the kept screen draws again, so a scroll shows")

        fixture.session.setAppActive(false)
        XCTAssertFalse(managed.isVisible, "the kept screen draws nothing in the background")
        fixture.session.setAppActive(true)
        XCTAssertTrue(managed.isVisible, "and draws again on return")
        await fixture.session.shutdown()
    }

    /// A reconnect's new terminal opens where the user had scrolled the kept one: the same number of rows
    /// above the bottom, or the bottom when the kept one was there or the new one holds too little history.
    func testKeptScrollPositionCarriesToTheNewTerminal() async throws {
        let kept = try await makeNativeFixture()
        defer { kept.window.isHidden = true }
        let fresh = try await makeNativeFixture()
        defer { fresh.window.isHidden = true }
        let short = try await makeNativeFixture()
        defer { short.window.isHidden = true }
        for fixture in [kept, fresh, short] { fixture.session.handleStateForTesting(.ready) }
        try await fillScrollback(kept, lines: 200)
        try await fillScrollback(fresh, lines: 200)
        try await fillScrollback(short, lines: 60)
        let keptSurface = try XCTUnwrap(kept.surface.renderer.managedSurface)
        let freshSurface = try XCTUnwrap(fresh.surface.renderer.managedSurface)
        let shortSurface = try XCTUnwrap(short.surface.renderer.managedSurface)

        XCTAssertEqual(keptSurface.keptScrollPosition, .bottom)
        freshSurface.restore(keptSurface.keptScrollPosition)
        XCTAssertEqual(freshSurface.scrollState.offset, freshSurface.scrollState.maxRow, "at the bottom stays there")

        let keptMax = keptSurface.scrollState.maxRow
        XCTAssertGreaterThan(keptMax, 100)
        keptSurface.scrollToPosition(row: keptMax - 40, cellOffset: 0)
        let position = keptSurface.keptScrollPosition
        XCTAssertEqual(position, .rowsAboveBottom(40, cellOffset: 0))

        freshSurface.restore(position)
        XCTAssertEqual(freshSurface.scrollState.maxRow - freshSurface.scrollState.offset, 40)

        keptSurface.scrollToPosition(row: 0, cellOffset: 0)
        shortSurface.restore(keptSurface.keptScrollPosition)
        XCTAssertLessThan(shortSurface.scrollState.maxRow, keptMax)
        XCTAssertGreaterThan(shortSurface.scrollState.maxRow, 0)
        XCTAssertEqual(
            shortSurface.scrollState.offset, shortSurface.scrollState.maxRow,
            "a history too short for the kept position opens at the bottom, not the top"
        )

        for fixture in [kept, fresh, short] { await fixture.session.shutdown() }
    }

    /// Output the pane printed while the connection was down moves the new terminal's bottom, so the kept
    /// position's rows above the bottom land that many lines too low. The new terminal finds the kept viewport's
    /// top rows by their text and opens there instead; with nothing to find, the count stands.
    func testAReconnectOpensAtTheSameLinesWhenThePanePrintedMeanwhile() async throws {
        let kept = try await makeNativeFixture()
        defer { kept.window.isHidden = true }
        let fresh = try await makeNativeFixture()
        defer { fresh.window.isHidden = true }
        for fixture in [kept, fresh] { fixture.session.handleStateForTesting(.ready) }
        try await fillScrollback(kept, lines: 200)
        try await fillScrollback(fresh, lines: 225)
        let keptSurface = try XCTUnwrap(kept.surface.renderer.managedSurface)
        let freshSurface = try XCTUnwrap(fresh.surface.renderer.managedSurface)

        keptSurface.scrollToPosition(row: keptSurface.scrollState.maxRow - 60, cellOffset: 0)
        let anchor = keptSurface.keptScrollAnchor
        XCTAssertEqual(anchor.position, .rowsAboveBottom(60, cellOffset: 0))
        XCTAssertTrue(anchor.isFindable, "\(anchor.topRows)")
        let keptRows = try XCTUnwrap(keptSurface.readViewportRowsForTesting())

        freshSurface.restore(anchor)

        XCTAssertEqual(
            try XCTUnwrap(freshSurface.readViewportRowsForTesting()).prefix(GhosttyKeptScrollAnchor.rowCount),
            keptRows.prefix(GhosttyKeptScrollAnchor.rowCount),
            "the new terminal shows the lines the kept one showed"
        )
        XCTAssertEqual(freshSurface.scrollState.maxRow - freshSurface.scrollState.offset, 85, "25 lines printed meanwhile")

        let lost = GhosttyKeptScrollAnchor(position: .rowsAboveBottom(60, cellOffset: 0), topRows: ["gone", "", "too"])
        freshSurface.restore(lost)
        XCTAssertEqual(freshSurface.scrollState.maxRow - freshSurface.scrollState.offset, 60, "unfound rows keep the count")

        for fixture in [kept, fresh] { await fixture.session.shutdown() }
    }

    /// A restored place whose rows were found at once isn't settled by the find: the last screen kept over the pane
    /// waits until the rows have stayed where they are for the stable window, so it never shows them being put back.
    func testARestoredPlaceSettlesOnlyOnceItsRowsAreStill() async throws {
        let kept = try await makeNativeFixture()
        defer { kept.window.isHidden = true }
        let fresh = try await makeNativeFixture()
        defer { fresh.window.isHidden = true }
        for fixture in [kept, fresh] { fixture.session.handleStateForTesting(.ready) }
        try await fillScrollback(kept, lines: 200)
        try await fillScrollback(fresh, lines: 225)
        let keptSurface = try XCTUnwrap(kept.surface.renderer.managedSurface)
        let freshSurface = try XCTUnwrap(fresh.surface.renderer.managedSurface)
        keptSurface.scrollToPosition(row: keptSurface.scrollState.maxRow - 60, cellOffset: 0)
        let anchor = keptSurface.keptScrollAnchor
        XCTAssertTrue(anchor.isFindable, "\(anchor.topRows)")

        let restoredAt = ContinuousClock.now
        XCTAssertTrue(freshSurface.restore(anchor), "a place found at once counted as settled")
        let settlements = Settlements(freshSurface)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(settlements.all, [], "settled before the rows were still for the window")
        try await waitUntil { !settlements.all.isEmpty }
        XCTAssertEqual(settlements.all, [.found])
        let settledAfter = try XCTUnwrap(settlements.at) - restoredAt
        XCTAssertGreaterThanOrEqual(settledAfter, GhosttyManagedSurface.heldAnchorStableWindow)
        freshSurface.releaseHeldAnchor()
        XCTAssertEqual(settlements.all, [.found], "the release settled it again")

        for fixture in [kept, fresh] { await fixture.session.shutdown() }
    }

    /// A held place whose search found nothing skips the next search while the offset and history length stay the
    /// same, but tmux's new size for the pane, or a clear, can rewrite the history in place at the same length:
    /// after either, the next change searches again.
    func testAHistoryRewriteMakesAHeldPlaceSearchAgain() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        // The output's last change reaches main up to a display frame later.
        try await Task.sleep(for: .milliseconds(100))
        let renderer = fixture.surface.renderer
        // The clear below is heard of too late by the app's own limit.
        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        let managed = try XCTUnwrap(renderer.managedSurface)
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(60, cellOffset: 0), topRows: ["not back yet", "nor this", "nor that"]
        )
        XCTAssertTrue(managed.restore(anchor), "rows not there are awaited")

        managed.terminalDidChange()
        managed.terminalDidChange()
        renderer.noteTmuxSize(columns: 83, rows: 44)
        renderer.noteTmuxSize(columns: 90, rows: 44)
        managed.terminalDidChange()
        managed.terminalDidChange()
        // The size's hold would take the clear over (the place it keeps); a clear heard of too late holds nothing.
        managed.endRedrawSettleForInactiveScene()
        let now = ContinuousClock.now
        renderer.noteCleared(scannedAt: now - .seconds(1), now: now)
        managed.terminalDidChange()
        managed.releaseHeldAnchor()

        let released = logLines(store).first { $0.contains(" anchor.released ") } ?? "no anchor.released"
        XCTAssertTrue(released.contains(" searches=4 "), released)
        XCTAssertTrue(released.contains(" skipped=1"), released)

        await fixture.session.shutdown()
    }

    /// tmux's pause of the pane (`%pause`) comes before the client's recapture of it, which can rewrite its history
    /// in place: a held place whose search found nothing searches again after it.
    func testAPauseOfThePaneMakesAHeldPlaceSearchAgain() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        // The output's last change reaches main up to a display frame later.
        try await Task.sleep(for: .milliseconds(100))
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(60, cellOffset: 0), topRows: ["not back yet", "nor this", "nor that"]
        )
        XCTAssertTrue(managed.restore(anchor), "rows not there are awaited")

        managed.terminalDidChange()
        managed.terminalDidChange()
        controller.pump(Data("%pause %0\n".utf8))
        await drain(controller)
        managed.terminalDidChange()
        managed.releaseHeldAnchor()

        let released = logLines(store).first { $0.contains(" anchor.released ") } ?? "no anchor.released"
        XCTAssertTrue(released.contains(" searches=2 "), released)
        XCTAssertTrue(released.contains(" skipped=1"), released)

        await fixture.session.shutdown()
    }

    /// Records a surface's `onAnchorSettled` calls.
    @MainActor
    private final class Settlements {
        private(set) var all: [GhosttyManagedSurface.AnchorSettlement] = []
        private(set) var at: ContinuousClock.Instant?

        init(_ surface: GhosttyManagedSurface) {
            surface.onAnchorSettled = { [weak self] settlement in
                self?.all.append(settlement)
                self?.at = .now
            }
        }
    }

    /// A held place sees every terminal change while a reconnect settles, a hundred or more with a spinner. While its
    /// rows stay on screen a change neither looks for them nor moves the viewport (each look used to reach the screen
    /// as a flash of another place); the log gets no reapply lines, and the release says none were needed.
    func testAHeldAnchorWhoseRowsStayOnScreenIsLeftAlone() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let kept = try await makeNativeFixture()
        defer { kept.window.isHidden = true }
        let fresh = try await makeNativeFixture()
        defer { fresh.window.isHidden = true }
        for fixture in [kept, fresh] { fixture.session.handleStateForTesting(.ready) }
        try await fillScrollback(kept, lines: 200)
        try await fillScrollback(fresh, lines: 200)
        let keptSurface = try XCTUnwrap(kept.surface.renderer.managedSurface)
        let freshSurface = try XCTUnwrap(fresh.surface.renderer.managedSurface)
        keptSurface.scrollToPosition(row: keptSurface.scrollState.maxRow - 60, cellOffset: 0)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        freshSurface.restore(keptSurface.keptScrollAnchor)
        let restored = freshSurface.scrollState
        for _ in 0..<50 { freshSurface.terminalDidChange() }
        XCTAssertEqual(freshSurface.scrollState, restored, "the viewport moved")
        XCTAssertNil(freshSurface.redrawSettleFrame, "a frame was held over the pane")
        freshSurface.releaseHeldAnchor()

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let reapplied = lines.filter { $0.contains(" anchor.reapplied ") }
        XCTAssertEqual(reapplied.count, 0, "\(reapplied)")
        let released = try XCTUnwrap(lines.first { $0.contains(" anchor.released ") }, "\(lines)")
        XCTAssertTrue(released.contains(" reapplied=0 searches=0"), released)

        for fixture in [kept, fresh] { await fixture.session.shutdown() }
    }

    /// A reconnect's place in the tall grid's region rests the new pane at Ghostty's bottom with the place's rows a
    /// rest's rows down the viewport. Found there, they are on screen: the viewport doesn't move for them, the
    /// restore logs no distance, and later terminal changes neither look for them nor move anything.
    func testAPlaceInTheGridRegionIsFoundWhereTheRestShowsIt() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)
        let rest = 4
        let rows = try XCTUnwrap(surface.readViewportRowsForTesting())
        let topRows = Array(rows.dropFirst(rest).prefix(GhosttyKeptScrollAnchor.rowCount))
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(6, cellOffset: 0), topRows: topRows, travelRows: 10
        )
        XCTAssertTrue(anchor.isFindable, "\(topRows)")
        let store = VoiceMuxLogger.shared.store
        store.clear()

        surface.restore(anchor)
        XCTAssertEqual(surface.gridScroll.restRows, UInt64(rest))
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the viewport moved")
        let restored = surface.scrollState
        for _ in 0..<20 { surface.terminalDidChange() }
        XCTAssertEqual(surface.scrollState, restored, "the viewport moved")
        surface.releaseHeldAnchor()

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let restoredLine = try XCTUnwrap(lines.first { $0.contains(" anchor.restored ") }, "\(lines)")
        XCTAssertTrue(restoredLine.contains(" found=true distance=0 "), restoredLine)
        XCTAssertEqual(lines.filter { $0.contains(" anchor.reapplied ") }.count, 0)
        let released = try XCTUnwrap(lines.first { $0.contains(" anchor.released ") }, "\(lines)")
        XCTAssertTrue(released.contains(" reapplied=0 searches=0"), released)

        await fixture.session.shutdown()
    }

    /// Rows pushed into the history from the tall grid's top while the user rests in the grid region move the rest
    /// up with what it showed, but only with the frame that shows them moved: Ghostty's state has them before its
    /// renderer draws them, and a rest moved on the state alone takes the picture of the old rows up a row for a
    /// frame (the scroll soak's one-row flash scrolled up under streaming output).
    func testARestInTheGridMovesWithTheFrameThatShowsTheRowsPushedIntoTheHistory() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)
        surface.updateGridScroll { grid in
            grid.take(targetRows: 20)
            return grid.rest(atRows: 10, targetRows: 20)
        }
        let bottomBefore = surface.scrollState.maxRow

        let output = (1...3).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        XCTAssertEqual(surface.scrollState.maxRow, bottomBefore + 3)
        XCTAssertEqual(surface.gridScroll.restRows, 10, "the rest moved before a frame showed the rows moved")

        XCTAssertTrue(surface.rendererShowedFrame())
        XCTAssertEqual(surface.gridScroll.restRows, 7, "the rest didn't go up with the rows the frame shows")
        XCTAssertFalse(surface.rendererShowedFrame(), "the next frame moved the rest again")

        // With no frame for them, the rows move the rest after the fallback's wait, once.
        fixture.session.controller.pump(Data("%output %0 one more\\015\\012\n".utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        XCTAssertEqual(surface.gridScroll.restRows, 7)
        try await Task.sleep(for: .seconds(GhosttyManagedSurface.historyFrameFallback * 3))
        XCTAssertEqual(surface.gridScroll.restRows, 6, "rows no frame showed never moved the rest")
        XCTAssertFalse(surface.rendererShowedFrame())
        await fixture.session.shutdown()
    }

    /// With a kit whose frames carry the scroll state they were drawn at (`GhosttyFrameRows.scroll`, version 2), a rest
    /// in the grid moves only with a frame, by the rows it shows pushed into the history since the frame before it:
    /// not on the terminal's newer state, not with a frame drawn before the rows, and not after a fallback's wait. A
    /// frame that shows rows before the terminal's state is read moves it at once, rather than a frame or a fallback
    /// later (the soak's forward catch-ups of 120 to 180 ms).
    func testARestInTheGridMovesWithTheFrameWhoseScrollStateShowsTheRowsPushedIntoTheHistory() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)
        surface.updateGridScroll { grid in
            grid.take(targetRows: 20)
            return grid.rest(atRows: 10, targetRows: 20)
        }
        let before = surface.scrollState
        XCTAssertFalse(surface.rendererShowedFrame(scroll: before))
        XCTAssertEqual(surface.gridScroll.restRows, 10)

        let output = (1...3).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        let after = surface.scrollState
        XCTAssertEqual(after.maxRow, before.maxRow + 3)
        XCTAssertEqual(surface.gridScroll.restRows, 10, "the terminal's state moved the rest")
        XCTAssertFalse(surface.rendererShowedFrame(scroll: before), "a frame drawn before the rows moved the rest")
        XCTAssertEqual(surface.gridScroll.restRows, 10)
        try await Task.sleep(for: .seconds(GhosttyManagedSurface.historyFrameFallback * 3))
        XCTAssertEqual(surface.gridScroll.restRows, 10, "a fallback moved the rest that a frame moves")
        XCTAssertTrue(surface.rendererShowedFrame(scroll: after))
        XCTAssertEqual(surface.gridScroll.restRows, 7, "the rest didn't go up with the rows the frame shows")
        XCTAssertFalse(surface.rendererShowedFrame(scroll: after), "the same rows moved the rest again")

        // The frame comes before the terminal's state is read: the rest moves with it, and the read moves it no more.
        let ahead = GhosttySurfaceScrollState(total: after.total + 2, offset: after.offset + 2, len: after.len, cellOffset: 0)
        XCTAssertTrue(surface.rendererShowedFrame(scroll: ahead))
        XCTAssertEqual(surface.gridScroll.restRows, 5)
        fixture.session.controller.pump(Data("%output %0 one\\015\\012\n%output %0 two\\015\\012\n".utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        XCTAssertEqual(surface.scrollState.maxRow, ahead.maxRow)
        try await Task.sleep(for: .seconds(GhosttyManagedSurface.historyFrameFallback * 3))
        XCTAssertEqual(surface.gridScroll.restRows, 5, "the terminal's state moved the rest the frame had moved")
        await fixture.session.shutdown()
    }

    /// Output pushing a rest near the tall grid's top row has Ghostty's viewport go up ahead of the place, to a row
    /// above its bottom that it keeps as output comes, while frames drawn at the bottom still show the place: so no
    /// frame on screen ever starts below it, as one drawn at the followed bottom did once the place went past the
    /// grid's top (the soak's at-rest jumps). The rest stands until a frame drawn at the moved viewport is on screen.
    func testOutputPushingARestNearTheGridsTopPinsTheViewportAheadOfThePlace() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        surface.updateGridScroll { grid in
            grid.take(targetRows: 20)
            return grid.rest(atRows: 12, targetRows: 20)
        }
        let before = surface.scrollState
        XCTAssertFalse(surface.rendererShowedFrame(scroll: before))
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 8)

        let output = (1...3).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        let after = surface.scrollState
        XCTAssertEqual(after.maxRow, before.maxRow + 3)
        XCTAssertTrue(surface.rendererShowedFrame(scroll: after))
        XCTAssertEqual(surface.gridScroll.restRows, 9, "the rest didn't go up with the rows the frame shows")
        XCTAssertEqual(surface.scrollState.offset, after.maxRow - 1, "the viewport didn't go up ahead of the place")
        XCTAssertEqual(surface.gridScroll.pinLiftRows, 10)
        XCTAssertTrue(surface.gridScroll.pinAwaitsFrame)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 11, "the place moved as the viewport went up")

        // A frame drawn at the bottom before the move is still the place's.
        XCTAssertFalse(surface.rendererShowedFrame(scroll: after))
        XCTAssertTrue(surface.gridScroll.pinAwaitsFrame)
        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState))
        XCTAssertNil(surface.gridScroll.restRows)
        XCTAssertFalse(surface.gridScroll.pinAwaitsFrame)
        XCTAssertEqual(surface.gridScroll.pinLiftRows, 10)

        // More output: Ghostty keeps the pinned row, and the place stays on it.
        fixture.session.controller.pump(Data("%output %0 one\\015\\012\n%output %0 two\\015\\012\n".utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        XCTAssertEqual(surface.scrollState.maxRow, after.maxRow + 2)
        XCTAssertEqual(surface.scrollState.offset, after.maxRow - 1, "Ghostty's viewport followed the output")
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 13)
        await fixture.session.shutdown()
    }

    /// A pane with output coming: a scroll that comes to rest in the grid pins there and then, before output can push
    /// the rest past the top in one burst; not while the drag holds the pin off.
    func testARestInTheGridPinsTheViewportAtTheRestWhileOutputComes() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let frame = try await showOutputFrame(fixture, surface, lines: 2)
        surface.updateGridScroll { grid in
            grid.holdPin()
            return grid.userRest(atRows: 4, targetRows: 20)
        }
        surface.pinAtGridRest()
        XCTAssertNil(surface.gridScroll.pinLiftRows, "a pin came while the drag held it off")
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow)

        surface.updateGridScroll { $0.releasePin() }
        surface.pinAtGridRest()
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow - 1, "the viewport didn't go up ahead of the rest")
        XCTAssertEqual(surface.gridScroll.pinLiftRows, 5)
        XCTAssertTrue(surface.gridScroll.pinAwaitsFrame)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 16, "the place moved as the viewport went up")
        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState))
        XCTAssertNil(surface.gridScroll.restRows)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 16)
        await fixture.session.shutdown()
    }

    /// A pane with no output coming isn't pinned at rest: Ghostty stays at its bottom with the rest in the grid, so
    /// the place a reconnect keeps and the rows read from the viewport are the rest's.
    func testARestWithNoOutputComingStaysInTheGridForAReconnect() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let frame = surface.scrollState
        XCTAssertFalse(surface.rendererShowedFrame(scroll: frame))
        surface.updateGridScroll { $0.userRest(atRows: 4, targetRows: 20) }
        surface.pinAtGridRest()
        XCTAssertNil(surface.gridScroll.pinLiftRows, "an idle pane pinned at rest")
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow)
        XCTAssertEqual(surface.keptScrollAnchor.position, .rowsAboveBottom(16, cellOffset: 0))
        await fixture.session.shutdown()
    }

    /// A pin goes once output stops: Ghostty's viewport goes back to the bottom with the place's rest in the grid,
    /// and the pane stays laid out pinned until a frame drawn there shows, so the place doesn't move.
    func testAPinGoesBackToTheGridOnceOutputStops() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let saved = GhosttyManagedSurface.pinIdleReturn
        defer { GhosttyManagedSurface.pinIdleReturn = saved }
        try await pinWithOutput(fixture, surface)
        let pinnedRow = surface.scrollState.offset
        let place = surface.rowsAboveFollowedBottom

        surface.returnPinIfIdle()
        XCTAssertEqual(surface.scrollState.offset, pinnedRow, "the pin went back with output just in")
        GhosttyManagedSurface.pinIdleReturn = 0
        surface.returnPinIfIdle()
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the viewport didn't go back")
        XCTAssertEqual(surface.gridScroll.pinReturnRow, pinnedRow)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, place, "the place moved before a frame at the bottom")
        let pinnedFrame = GhosttySurfaceScrollState(
            total: surface.scrollState.total, offset: pinnedRow, len: surface.scrollState.len, cellOffset: 0
        )
        XCTAssertFalse(surface.rendererShowedFrame(scroll: pinnedFrame), "a frame from the pin ended the return")
        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState))
        XCTAssertNil(surface.gridScroll.pinLiftRows)
        XCTAssertNotNil(surface.gridScroll.restRows)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, place, "the place moved as the pin went")
        await fixture.session.shutdown()
    }

    /// A drag that begins on a pinned place starts from the place without the pin: Ghostty's viewport at its bottom
    /// with the rest in the grid, as the drag moves it from there.
    func testADragStartingOnAPinStartsFromThePlaceWithoutIt() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        try await pinWithOutput(fixture, surface)
        let place = surface.rowsAboveFollowedBottom
        surface.settlePinForDrag()
        XCTAssertNil(surface.gridScroll.pinLiftRows)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the viewport stayed pinned")
        XCTAssertEqual(surface.rowsAboveFollowedBottom, place, "the place moved as the pin went")
        await fixture.session.shutdown()
    }

    /// A rest in the grid made while the link stalls, with no output to pin for, and then the stalled output in one
    /// burst past the place: Ghostty stops its viewport at the place's row under its lock (the follow limit), rather
    /// than draw the burst at its bottom, whose frame no longer has the place's rows and which a pin from main came a
    /// frame too late for. The first frame drawn there pins the place with no lift, and more output leaves it.
    func testABurstPastARestInTheGridStopsGhosttysViewportAtThePlace() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let frame = surface.scrollState
        XCTAssertFalse(surface.rendererShowedFrame(scroll: frame))
        surface.updateGridScroll { $0.userRest(atRows: 4, targetRows: 20) }
        surface.pinAtGridRest()
        XCTAssertNil(surface.gridScroll.pinLiftRows, "an idle pane pinned at rest")
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow, "the rest moved the viewport")

        try await pumpLines(fixture, surface, 10)
        XCTAssertEqual(surface.scrollState.maxRow, frame.maxRow + 10)
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow + 4, "Ghostty's viewport followed the burst past the place")
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 16, "the place moved before a frame drawn at it")

        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState))
        XCTAssertNil(surface.gridScroll.restRows)
        XCTAssertEqual(surface.gridScroll.pinLiftRows, 0)
        XCTAssertFalse(surface.gridScroll.pinAwaitsFrame)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 26, "the place moved as the viewport stopped at it")

        try await pumpLines(fixture, surface, 2)
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow + 4, "Ghostty's viewport left the place")
        XCTAssertEqual(surface.rowsAboveFollowedBottom, 28)
        await fixture.session.shutdown()
    }

    /// A rest given up in the grid itself, a drag back down to the followed bottom with no move of Ghostty's viewport,
    /// takes its follow limit with it: output then never stops the viewport where the rest was.
    func testAFollowLimitGoesWithTheRestItWasFor() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let frame = surface.scrollState
        XCTAssertFalse(surface.rendererShowedFrame(scroll: frame))
        surface.updateGridScroll { $0.userRest(atRows: 6, targetRows: 20) }
        surface.updateGridScroll { $0.userRest(atRows: nil, targetRows: 20) }
        XCTAssertEqual(surface.scrollState.offset, frame.maxRow)
        try await pumpLines(fixture, surface, 12)
        XCTAssertEqual(surface.scrollState.maxRow, frame.maxRow + 12)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "a limit outlived its rest")
        await fixture.session.shutdown()
    }

    /// A pin going back to the bottom once output stopped, and a burst before the bottom's frame: Ghostty stops its
    /// viewport at the place's row (the follow limit), so the place goes into the history where it was, rather than
    /// past the grid's top with the window following the bottom.
    func testABurstAsAPinGoesBackKeepsThePlace() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        let saved = GhosttyManagedSurface.pinIdleReturn
        defer { GhosttyManagedSurface.pinIdleReturn = saved }
        try await pinWithOutput(fixture, surface)
        let place = try XCTUnwrap(surface.gridScroll.pinPlaceRow(pinnedRow: surface.scrollState.offset))
        GhosttyManagedSurface.pinIdleReturn = 0
        surface.returnPinIfIdle()
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the viewport didn't go back")

        try await pumpLines(fixture, surface, 20)
        XCTAssertEqual(surface.scrollState.offset, place, "Ghostty's viewport followed the burst past the place")
        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState))
        XCTAssertNil(surface.gridScroll.pinLiftRows)
        XCTAssertNil(surface.gridScroll.restRows)
        XCTAssertEqual(surface.scrollState.offset, place)
        XCTAssertEqual(surface.rowsAboveFollowedBottom, surface.scrollState.maxRow - place + 20,
                       "the place isn't the history row the viewport stopped at")
        await fixture.session.shutdown()
    }

    /// Pumps `count` lines into pane 0 and reads Ghostty's state.
    private func pumpLines(_ fixture: NativeFixture, _ surface: GhosttyManagedSurface, _ count: Int) async throws {
        let output = (1...count).map { "%output %0 burst \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
    }

    private func makeGridFixture() async throws -> (NativeFixture, GhosttyManagedSurface) {
        let fixture = try await makeNativeFixture()
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        surface.terminalDidChange()
        surface.updateGridScroll { $0.take(targetRows: 20) }
        return (fixture, surface)
    }

    /// Shows a frame at the bottom, then one with `lines` more rows in the history: output is coming.
    @discardableResult
    private func showOutputFrame(
        _ fixture: NativeFixture, _ surface: GhosttyManagedSurface, lines: Int
    ) async throws -> GhosttySurfaceScrollState {
        XCTAssertFalse(surface.rendererShowedFrame(scroll: surface.scrollState))
        let output = (1...lines).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        surface.rendererShowedFrame(scroll: surface.scrollState)
        return surface.scrollState
    }

    /// Rests 12 rows into a 20-row travel, and output pushes it up: pinned, with its frame shown.
    private func pinWithOutput(_ fixture: NativeFixture, _ surface: GhosttyManagedSurface) async throws {
        surface.updateGridScroll { $0.rest(atRows: 12, targetRows: 20) }
        try await showOutputFrame(fixture, surface, lines: 3)
        XCTAssertNotNil(surface.gridScroll.pinLiftRows, "output didn't pin the rest")
        XCTAssertTrue(surface.rendererShowedFrame(scroll: surface.scrollState))
        XCTAssertFalse(surface.gridScroll.pinAwaitsFrame)
    }

    /// The scroll probe reads a frame's rows by their numbers in the screen (`readScreenRowsForTesting`): at the
    /// viewport's own scroll state they are the viewport's rows, and a frame drawn rows earlier reads the rows it drew.
    func testRowsReadByNumberAreTheRowsAFrameAtThatScrollStateDrew() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        surface.terminalDidChange()
        let state = surface.scrollState
        let viewport = try XCTUnwrap(surface.readViewportRowsForTesting())
        let byNumber = try XCTUnwrap(surface.readScreenRowsForTesting(drawnAt: state))
        XCTAssertEqual(byNumber, viewport)
        let earlier = GhosttySurfaceScrollState(total: state.total, offset: state.offset - 1, len: state.len, cellOffset: 0)
        let earlierRows = try XCTUnwrap(surface.readScreenRowsForTesting(drawnAt: earlier))
        XCTAssertEqual(Array(earlierRows.dropFirst().prefix(viewport.count - 1)), Array(viewport.prefix(viewport.count - 1)))
        await fixture.session.shutdown()
    }

    /// Ink clears its screen and history before it reprints. A full clear of the pane on screen, at its bottom,
    /// holds the frame it showed over the reprint as a `clear` hold, logged as `pane.cleared`; ordinary output
    /// holds nothing. A pane scrolled up starts none (that is the held place's job), and neither does a clear that
    /// reached main too late to find the frame from before it on screen.
    func testAFullClearAtTheBottomHoldsTheFrameOverTheReprint() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 100)
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        fixture.session.controller.pump(Data(#"%output %0 more output\015\012"#.utf8 + Data("\n".utf8)))
        await drain(fixture.session.controller)
        XCTAssertNil(managed.redrawHoldCause, "ordinary output held a frame")

        fixture.session.controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(fixture.session.controller)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        XCTAssertNotNil(managed.redrawSettleFrame, "the frame on screen is held")
        try await waitUntil { !managed.isHoldingRedraw }

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let cleared = lines.filter { $0.contains(" pane.cleared ") }
        XCTAssertEqual(cleared.count, 1, "\(cleared)")
        XCTAssertTrue(cleared.first?.contains("held=true reason=held late_ms=") == true, "\(cleared)")
        let settled = try XCTUnwrap(lines.first { $0.contains(" redraw.settled ") }, "\(lines)")
        XCTAssertTrue(settled.contains("cause=clear"), settled)

        fixture.surface.renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        let scannedAt = ContinuousClock.now
        XCTAssertEqual(
            fixture.surface.renderer.noteCleared(scannedAt: scannedAt, now: scannedAt + .milliseconds(13)), .late
        )
        XCTAssertNil(managed.redrawHoldCause, "a late clear held a frame")
        XCTAssertEqual(
            fixture.surface.renderer.noteCleared(scannedAt: scannedAt, now: scannedAt + .milliseconds(12)), .held
        )
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        try await waitUntil { !managed.isHoldingRedraw }

        try await fillScrollback(fixture, lines: 100)
        managed.scrollToPosition(row: managed.scrollState.maxRow - 30, cellOffset: 0)
        fixture.session.controller.pump(Data(#"%output %0 \033[3J"#.utf8 + Data("\n".utf8)))
        await drain(fixture.session.controller)
        XCTAssertNil(managed.redrawHoldCause, "a pane scrolled up held a frame")

        await fixture.session.shutdown()
    }

    /// Ink clears and reprints inside one synchronized update. The clear holds the frame, and once the update ends
    /// the hold ends soon after (`synced`), though a spinner keeps the output busier than the quiet window.
    func testTheEndOfTheUpdateAClearWasInEndsItsHold() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 100)
        // The output's last change reaches main up to a display frame later; then the clear's goes at once.
        try await Task.sleep(for: .milliseconds(100))
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        let controller = try XCTUnwrap(fixture.session.controller)
        controller.pump(Data(#"%output %0 \033[?2026h\033[2J\033[3J\033[Hline 1\015\012"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        try await Task.sleep(for: .milliseconds(40))
        controller.pump(Data(#"%output %0 line 2\015\012\033[?2026l"#.utf8 + Data("\n".utf8)))
        let ended = ContinuousClock.now
        // A spinner every 40 ms, under the quiet window.
        for frame in 0..<8 where managed.isHoldingRedraw {
            controller.pump(Data(#"%output %0 \015\033[2K"#.utf8 + Data("spin \(frame)\n".utf8)))
            try await Task.sleep(for: .milliseconds(40))
        }
        try await waitUntil { !managed.isHoldingRedraw }
        XCTAssertLessThan(ContinuousClock.now - ended, .milliseconds(250), "the hold outlasted the update")

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let settled = try XCTUnwrap(lines.first { $0.contains(" redraw.settled ") }, "\(lines)")
        XCTAssertTrue(settled.contains("cause=clear"), settled)
        XCTAssertTrue(settled.contains("ended=synced"), settled)
        let fromEnd = settled.components(separatedBy: "from_sync_end_ms=").last?.prefix { $0.isNumber }
        XCTAssertLessThan(Int(fromEnd ?? "") ?? .max, 250, "the update's end to the release: \(settled)")

        await fixture.session.shutdown()
    }

    // MARK: A switch to a pane tmux resized

    /// The frame a switch holds over the arriving pane is the leaving pane's as it showed it. A switch tmux brings
    /// (another window's pane, say) hides the leaving pane before the switch's hold reads its frame, and Ghostty
    /// releases a hidden surface's swap chain, whose released buffer the layer still shows: the hold read zeros, a
    /// black pane, on the simulator. The pane keeps the frame it showed as it hid, and gives that one until it shows
    /// again.
    func testAHiddenPanesFrameIsTheOneItShowedAsItHid() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 50)
        try await Task.sleep(for: .milliseconds(100))
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)

        fixture.surface.renderer.setPresented(false)
        try await Task.sleep(for: .milliseconds(150))
        let held = try XCTUnwrap(managed.currentFrame(), "the hidden pane gave no frame")
        XCTAssertTrue(held === managed.currentFrame(), "the hidden pane's frame was read again from its released layer")

        fixture.surface.renderer.setPresented(true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(held === managed.currentFrame(), "the shown pane gave the frame it kept as it hid")

        await fixture.session.shutdown()
    }

    /// A pane on its alternate screen keeps the frame it showed as it hid past the second a hidden pane's frame is
    /// kept, for a switch back to it to hold its own program's screen; only at the size it hid at, so a held frame
    /// is never stretched. Showing the pane, its program leaving the alternate screen, or a memory warning drops it:
    /// the warning is the only bound on the frames hidden panes keep.
    func testAHiddenFullScreenPaneKeepsItsFrameForASwitchBackAtItsSize() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 50)
        try await Task.sleep(for: .milliseconds(100))
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let size = managed.controlSurface.currentSize()
        let columns = UInt32(size.columns), rows = UInt32(size.rows)
        managed.tmuxCells = (columns, rows)
        let atItsSize = GhosttyTerminalGridRect(x: 0, y: 0, columns: columns, rows: rows)
        func hide() async throws {
            fixture.surface.renderer.setPresented(false)
            try await Task.sleep(for: .milliseconds(150))
        }
        func show() async throws {
            fixture.surface.renderer.setPresented(true)
            try await Task.sleep(for: .milliseconds(100))
        }

        managed.isOnAlternateScreen = true
        try await hide()
        try await Task.sleep(for: .milliseconds(1100))
        let kept = try XCTUnwrap(managed.keptFrame(toShowAt: atItsSize), "the full-screen pane kept no frame past a second")
        XCTAssertEqual(kept.width, managed.currentFrame()?.width, "the kept frame isn't the pane's")
        XCTAssertNil(
            managed.keptFrame(toShowAt: GhosttyTerminalGridRect(x: 0, y: 0, columns: columns + 10, rows: rows)),
            "a frame kept at another size would be stretched"
        )
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertNil(managed.keptFrame(toShowAt: atItsSize), "a memory warning left the kept frame")

        try await show()
        try await hide()
        XCTAssertNotNil(managed.keptFrame(toShowAt: atItsSize), "the pane hid again without keeping its frame")
        managed.isOnAlternateScreen = false
        XCTAssertNil(managed.keptFrame(toShowAt: atItsSize), "the program left its screen, and its frame stayed")

        managed.isOnAlternateScreen = true
        try await show()
        try await hide()
        try await show()
        XCTAssertNil(managed.keptFrame(toShowAt: atItsSize), "the shown pane still keeps the frame it hid with")

        managed.isOnAlternateScreen = false
        try await hide()
        XCTAssertNil(managed.keptFrame(toShowAt: atItsSize), "a pane on its primary screen kept a frame for a switch")

        await fixture.session.shutdown()
    }

    /// A zoomed window's hidden pane keeps its split width, and a switch to it makes tmux resize it just before it
    /// shows; its program redraws for the size only later (pi 800 ms on a phone). The switch's hold keeps the leaving
    /// pane's frame up until the pane's program redraws: its first output after the switch, which the controller finds,
    /// not a quiet moment, and not the pane's recapture. A switch to a pane tmux didn't resize, or whose program
    /// redrew before the switch's hold, holds only for a quiet moment as before.
    func testASwitchToAPaneResizedOffScreenHoldsUntilItsProgramRedraws() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 50)
        try await Task.sleep(for: .milliseconds(100))
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let controller = try XCTUnwrap(fixture.session.controller)

        controller.pump(Data("%window-pane-changed @0 %0\n".utf8))
        await drain(controller)
        managed.noteTmuxSizeOffScreen()
        managed.beginRedrawSettle(.paneSwitch) { managed.currentFrame() }
        XCTAssertEqual(managed.redrawHoldCause, .paneSwitch)
        // The pane's recapture changes its terminal, but isn't its program's redraw.
        managed.terminalDidChange()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(managed.isHoldingRedraw, "the hold let the pane show before its program redrew")
        controller.pump(Data(#"%output %0 \033[2J\033[Hredrawn\015\012"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        let redrawn = ContinuousClock.now
        try await waitUntil { !managed.isHoldingRedraw }
        XCTAssertLessThan(ContinuousClock.now - redrawn, .milliseconds(400), "the hold outlasted the redraw")

        managed.beginRedrawSettle(.paneSwitch) { managed.currentFrame() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(managed.isHoldingRedraw, "a switch to a pane tmux didn't resize waited for a redraw")

        controller.pump(Data("%window-pane-changed @0 %0\n".utf8))
        await drain(controller)
        managed.noteTmuxSizeOffScreen()
        controller.pump(Data("%output %0 redrawn already\n".utf8))
        await drain(controller)
        managed.beginRedrawSettle(.paneSwitch) { managed.currentFrame() }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(managed.isHoldingRedraw, "a pane whose program redrew before the switch's hold waited again")

        await fixture.session.shutdown()
    }

    // MARK: A scrolled-up place across a full clear

    /// Where a scroll comes to rest above the bottom is kept as the pane's place, with its top rows, and dropped
    /// when one rests at the bottom. While output streams it is read again at most every 2 s, so its count of rows
    /// above the bottom follows the history.
    func testARestedScrollKeepsThePlaceAndOutputRefreshesIt() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let controller = try XCTUnwrap(fixture.session.controller)

        managed.noteScrollRested()
        XCTAssertNil(managed.scrolledAnchor, "a scroll at the bottom kept a place")
        managed.scrollToPosition(row: managed.scrollState.maxRow - 60, cellOffset: 0)
        XCTAssertNil(managed.scrolledAnchor, "a scroll that hasn't come to rest kept a place")
        managed.noteScrollRested()
        let anchor = try XCTUnwrap(managed.scrolledAnchor)
        XCTAssertEqual(anchor.position, .rowsAboveBottom(60, cellOffset: 0))
        XCTAssertEqual(anchor.topRows, Array(try XCTUnwrap(managed.readViewportRowsForTesting()).prefix(3)))
        XCTAssertTrue(anchor.isFindable, "\(anchor.topRows)")

        controller.pump(Data((1...5).map { "%output %0 more \($0)\\015\\012\n" }.joined().utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { managed.scrollState.rowsAboveBottom == 65 }
        XCTAssertEqual(managed.scrolledAnchor, anchor, "output refreshed the place within 2 s")
        try await Task.sleep(for: .milliseconds(2100))
        controller.pump(Data(#"%output %0 one more\015\012"#.utf8 + Data("\n".utf8)))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { managed.scrolledAnchor?.position == .rowsAboveBottom(66, cellOffset: 0) }
        XCTAssertEqual(managed.scrolledAnchor?.topRows, anchor.topRows, "the refresh moved the viewport")

        managed.scrollToPosition(row: managed.scrollState.maxRow, cellOffset: 0)
        managed.noteScrollRested()
        XCTAssertNil(managed.scrolledAnchor, "a rest at the bottom kept the place")

        await fixture.session.shutdown()
    }

    /// Claude Code clears its screen and history and prints it all again. A pane scrolled up holds the frame it
    /// shows (its place) over the reprint, and once the reprint is in puts the place back on screen, found by its
    /// rows, before the frame goes: every move of the viewport, the search's looks too, happens under the frame,
    /// which is cut away, never crossfaded, so only the place reaches the screen.
    func testAFullClearWhileScrolledUpKeepsTheScrolledPlace() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let moves = ViewportMoves(managed)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        XCTAssertNotNil(managed.redrawSettleFrame, "the scrolled-up frame is held")
        controller.pump(Data(Self.lines(1...200).utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { !managed.isHoldingRedraw }

        XCTAssertEqual(try XCTUnwrap(managed.readViewportRowsForTesting()).prefix(3), before.prefix(3))
        XCTAssertEqual(managed.scrollState.rowsAboveBottom, 60)
        XCTAssertGreaterThan(moves.all, 0, "nothing moved the viewport")
        XCTAssertEqual(moves.unheld, 0, "the viewport moved with no frame held")
        XCTAssertTrue(managed.redrawSettleEndsWithCut, "the frame was crossfaded")
        let place = logLines(store).first { $0.contains(" redraw.place ") } ?? "no redraw.place"
        XCTAssertTrue(place.contains(" found=true"), place)
        XCTAssertFalse(place.contains("line "), "the log carries the rows' text: \(place)")

        await fixture.session.shutdown()
    }

    /// A program that reprints at another width breaks its lines elsewhere; the place's rows are compared without
    /// spaces or line breaks, so they are still found.
    func testAReprintAtAnotherWidthStillFindsTheScrolledPlace() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let anchor = try XCTUnwrap(managed.scrolledAnchor)
        let moves = ViewportMoves(managed)

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        let narrow = (1...200).map { "%output %0 lin\\015\\012e \($0)\\015\\012\n" }.joined()
        controller.pump(Data(narrow.utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { !managed.isHoldingRedraw }

        let after = try XCTUnwrap(managed.readViewportRowsForTesting())
        XCTAssertNotEqual(after.prefix(3), before.prefix(3), "the reprint wasn't at another width")
        XCTAssertTrue(GhosttyHeldAnchorPolicy.isShowing(anchor, in: after), "\(anchor.topRows) not at the top of \(after)")
        XCTAssertEqual(moves.unheld, 0, "the viewport moved with no frame held")

        await fixture.session.shutdown()
    }

    /// A reprint without the place's rows (they went past the history, or the width changed past what the compare
    /// allows) leaves the pane at the same rows above the bottom, as before, logged `found=false`; the frame waits
    /// for them until the history has been quiet for a while.
    func testAClearWhoseScrolledPlaceIsGoneKeepsItsRowsAboveTheBottom() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let moves = ViewportMoves(managed)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        // Main busy as the clear crosses to it, as a loaded simulator's can be: the clear's hop runs past the app's
        // limit (`GhosttyRedrawSettle.clearHopLimit`), which these tests widen.
        let busyUntil = Date().addingTimeInterval(0.03)
        while Date() < busyUntil {}
        await drain(controller)
        let other = (1...200).map { "%output %0 other \($0)\\015\\012\n" }.joined()
        controller.pump(Data(other.utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { !managed.isHoldingRedraw }

        let cleared = logLines(store).first { $0.contains(" pane.cleared ") } ?? "no pane.cleared"
        XCTAssertEqual(managed.scrollState.rowsAboveBottom, 60, cleared)
        XCTAssertEqual(moves.unheld, 0, "the viewport moved with no frame held")
        XCTAssertTrue(managed.redrawSettleEndsWithCut, "the frame was crossfaded")
        let place = logLines(store).first { $0.contains(" redraw.place ") } ?? "no redraw.place"
        XCTAssertTrue(place.contains(" found=false"), place)
        XCTAssertTrue(place.contains(" rows_above_bottom=60"), place)

        await fixture.session.shutdown()
    }

    /// The reprint can still be arriving when the clear's hold ends. The place then waits for its rows under the
    /// frame, looking for them as each part comes in, and is put back once they are.
    func testAReprintStillArrivingAfterTheClearsHoldIsWaitedForUnderTheFrame() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let moves = ViewportMoves(managed)

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        try await waitUntil { managed.redrawHoldCause == .anchorSearch }
        for part in stride(from: 1, through: 200, by: 50) {
            controller.pump(Data(Self.lines(part...(part + 49)).utf8))
            for _ in 0..<3 { await drain(controller) }
            try await Task.sleep(for: .milliseconds(30))
            if part < 101 { XCTAssertTrue(managed.isHoldingRedraw, "the frame went before the place's rows came") }
        }
        try await waitUntil { !managed.isHoldingRedraw }

        XCTAssertEqual(try XCTUnwrap(managed.readViewportRowsForTesting()).prefix(3), before.prefix(3))
        XCTAssertEqual(moves.unheld, 0, "the viewport moved with no frame held")

        await fixture.session.shutdown()
    }

    /// Typing during the clear's hold ends it at once, and the place isn't put back.
    func testTypingDuringAScrolledUpClearDropsThePlace() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        let moves = ViewportMoves(managed)
        managed.sendInput("x")
        XCTAssertFalse(managed.isHoldingRedraw, "typing left the frame up")
        controller.pump(Data(Self.lines(1...200).utf8))
        for _ in 0..<3 { await drain(controller) }
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertFalse(managed.isHoldingRedraw)
        XCTAssertEqual(moves.all, 0, "the place was put back after the typing")
        XCTAssertNil(logLines(store).first { $0.contains(" redraw.place ") })

        await fixture.session.shutdown()
    }

    /// The user's own scroll while the place waits for its rows ends the hold at once, and the place isn't put back.
    func testAScrollWhileThePlaceWaitsDropsIt() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        try await waitUntil { managed.redrawHoldCause == .anchorSearch }
        let moves = ViewportMoves(managed)
        // What a drag's start does (`GhosttyPaneScrollContainerView.scrollViewWillBeginDragging`).
        managed.releaseHeldAnchor()
        XCTAssertFalse(managed.isHoldingRedraw, "the scroll left the frame up")
        XCTAssertTrue(managed.redrawSettleEndsWithCut, "the search's frame was crossfaded into the scroll")
        controller.pump(Data(Self.lines(1...200).utf8))
        for _ in 0..<3 { await drain(controller) }
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertFalse(managed.isHoldingRedraw)
        XCTAssertEqual(moves.all, 0, "the place was put back after the scroll")
        XCTAssertNil(logLines(store).first { $0.contains(" redraw.place ") })

        await fixture.session.shutdown()
    }

    /// A drag's start lets the kept place go: a clear during the user's scroll holds nothing, and so can't put the
    /// last rest back over where the user scrolled to. The scroll's rest keeps the next place.
    func testADragStartDropsTheKeptPlaceSoAClearHoldsNothing() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        // What a drag's start does (`GhosttyPaneScrollContainerView.scrollViewWillBeginDragging`).
        managed.releaseHeldAnchor()
        XCTAssertNil(managed.scrolledAnchor, "the drag kept the last rest's place")
        managed.scrollToPosition(row: managed.scrollState.maxRow - 90, cellOffset: 0)
        let now = ContinuousClock.now
        XCTAssertEqual(fixture.surface.renderer.noteCleared(scannedAt: now, now: now), .scrolledUp)
        XCTAssertFalse(managed.isHoldingRedraw, "a clear during the drag held a frame")

        await fixture.session.shutdown()
    }

    /// A reconnect's restored place is kept as the pane's place, so a full clear after it puts it back.
    func testAReconnectsRestoredPlaceIsKeptForAClear() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let anchor = managed.keptScrollAnchor
        managed.releaseHeldAnchor()
        managed.scrollToPosition(row: managed.scrollState.maxRow, cellOffset: 0)
        XCTAssertNil(managed.scrolledAnchor)

        managed.restore(anchor)
        XCTAssertEqual(managed.scrolledAnchor, anchor, "the restored place wasn't kept")
        let moves = ViewportMoves(managed)
        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        controller.pump(Data(Self.lines(1...200).utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { !managed.isHoldingRedraw }

        XCTAssertEqual(try XCTUnwrap(managed.readViewportRowsForTesting()).prefix(3), before.prefix(3))
        XCTAssertEqual(moves.unheld, 0, "the viewport moved with no frame held")

        await fixture.session.shutdown()
    }

    /// A full clear that comes during a resize's hold, while scrolled up (the program's reprint at the new size),
    /// puts the kept place back once the hold ends, as a clear's own hold does, instead of leaving the pane at the
    /// bottom of the reprint. The reprint breaks its lines elsewhere, as at another width; the place is found by its
    /// rows' text, under the frame.
    func testAFullClearDuringAResizeHoldKeepsTheScrolledPlace() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let anchor = try XCTUnwrap(managed.scrolledAnchor)
        let moves = ViewportMoves(managed)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44))
        XCTAssertEqual(managed.redrawHoldCause, .resize)
        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)
        XCTAssertEqual(managed.redrawHoldCause, .resize, "the clear started a hold of its own")
        let narrow = (1...200).map { "%output %0 lin\\015\\012e \($0)\\015\\012\n" }.joined()
        controller.pump(Data(narrow.utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { !managed.isHoldingRedraw }

        let after = try XCTUnwrap(managed.readViewportRowsForTesting())
        XCTAssertNotEqual(after.prefix(3), before.prefix(3), "the reprint wasn't at another width")
        XCTAssertTrue(GhosttyHeldAnchorPolicy.isShowing(anchor, in: after), "\(anchor.topRows) not at the top of \(after)")
        XCTAssertEqual(moves.unheld, 0, "the viewport moved with no frame held")
        XCTAssertTrue(managed.redrawSettleEndsWithCut, "the frame was crossfaded")
        let lines = logLines(store)
        let place = lines.first { $0.contains(" redraw.place ") } ?? "no redraw.place"
        XCTAssertTrue(place.contains(" found=true"), place)
        let settled = lines.filter { $0.contains(" redraw.settled ") }
        XCTAssertTrue(settled.first?.contains("cause=resize") == true, "\(settled)")
        XCTAssertTrue(settled.last?.contains("cause=anchor_search ended=placed") == true, "\(settled)")

        await fixture.session.shutdown()
    }

    /// A resize's hold that sees no clear (a program that redraws only its screen) leaves a scrolled-up pane to the
    /// usual handling: no place is put back.
    func testAResizeHoldWithoutAClearPutsNoPlaceBack() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44))
        XCTAssertEqual(managed.redrawHoldCause, .resize)
        controller.pump(Data(Self.lines(201...205).utf8))
        for _ in 0..<3 { await drain(controller) }
        try await waitUntil { !managed.isHoldingRedraw }

        XCTAssertNil(logLines(store).first { $0.contains(" redraw.place ") })
        XCTAssertFalse(managed.redrawSettleEndsWithCut)

        await fixture.session.shutdown()
    }

    /// A pane with 200 lines, scrolled to rest 60 rows above its bottom, and the rows it shows there.
    private func scrolledUpFixture() async throws -> (NativeFixture, GhosttyManagedSurface, [String]) {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        addTeardownBlock { @MainActor in settings.setDetailed(wasDetailed) }
        let fixture = try await makeNativeFixture()
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        // The output's last change reaches main up to a display frame later; then the clear's goes at once.
        try await Task.sleep(for: .milliseconds(100))
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        managed.scrollToPosition(row: managed.scrollState.maxRow - 60, cellOffset: 0)
        managed.noteScrollRested()
        XCTAssertNotNil(managed.scrolledAnchor)
        return (fixture, managed, try XCTUnwrap(managed.readViewportRowsForTesting()))
    }

    private static func lines(_ numbers: ClosedRange<Int>) -> String {
        numbers.map { "%output %0 line \($0)\\015\\012\n" }.joined()
    }

    private func logLines(_ store: VoiceMuxLogStore) -> [String] {
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
    }

    /// Counts the surface's viewport moves, and those made with no frame held over it.
    @MainActor
    private final class ViewportMoves {
        private(set) var all = 0
        private(set) var unheld = 0

        init(_ surface: GhosttyManagedSurface) {
            surface.onViewportSetForTesting = { [weak self, unowned surface] in
                self?.all += 1
                if !surface.isHoldingRedraw { self?.unheld += 1 }
            }
        }
    }

    /// Claude Code wraps every frame in a synchronized update, its spinner's too, and keeps drawing at the old size
    /// before tmux's new size arrives and while it waits to reprint. Those updates' ends don't end a resize hold;
    /// the end of the update its reprint's clear is in does (`synced`).
    func testAResizeHoldWaitsPastTheSpinnersUpdatesForTheReprintsClear() async throws {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 20)
        try await Task.sleep(for: .milliseconds(100))
        let renderer = fixture.surface.renderer
        let managed = try XCTUnwrap(renderer.managedSurface)
        let controller = try XCTUnwrap(fixture.session.controller)
        let store = VoiceMuxLogger.shared.store
        store.clear()
        func spin(_ frames: Int) async throws {
            for frame in 0..<frames {
                let line: String = #"%output %0 \033[?2026h\015\033[2Kspin "# + "\(frame)" + #"\033[?2026l"# + "\n"
                controller.pump(Data(line.utf8))
                try await Task.sleep(for: .milliseconds(40))
            }
        }

        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44))
        XCTAssertEqual(managed.redrawHoldCause, .resize)
        try await spin(5)
        XCTAssertTrue(managed.isHoldingRedraw, "a spinner's update before tmux's size ended the hold")
        renderer.noteTmuxSize(columns: 90, rows: 44)
        try await spin(5)
        XCTAssertTrue(managed.isHoldingRedraw, "a spinner's update while the program waits to reprint ended the hold")

        controller.pump(Data(#"%output %0 \033[?2026h\033[2J\033[3J\033[Hline 1\015\012"#.utf8 + Data("\n".utf8)))
        try await Task.sleep(for: .milliseconds(40))
        controller.pump(Data(#"%output %0 line 2\015\012\033[?2026l"#.utf8 + Data("\n".utf8)))
        try await waitUntil { !managed.isHoldingRedraw }

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let settled = lines.filter { $0.contains(" redraw.settled ") }
        XCTAssertEqual(settled.count, 1, "\(settled)")
        XCTAssertTrue(settled.first?.contains("cause=resize ended=synced") == true, "\(settled)")

        await fixture.session.shutdown()
    }

    /// A program's synchronized update that runs past the render hold's timeout is ended then, and what it kept back
    /// would draw at once, half a screen. A pane on screen and at its bottom holds the frame it shows over the rest
    /// of the update, as for a clear, if main hears of the timeout before the renderer can draw that: in time
    /// (`clearHopLimit`), or the frame may already be the half screen. A hold already up waits for the rest of the
    /// update, once.
    func testARenderHoldTimeoutHoldsTheFrameOverTheRestOfTheUpdate() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 100)
        let renderer = fixture.surface.renderer
        let managed = try XCTUnwrap(renderer.managedSurface)

        renderer.clearHopLimit = GhosttyRedrawSettle.clearHopLimit
        let endedAt = ContinuousClock.now
        XCTAssertEqual(renderer.noteRenderHoldTimedOut(endedAt: endedAt, blockBegan: endedAt - .milliseconds(2500), now: endedAt + .milliseconds(13)), .late)
        XCTAssertNil(managed.redrawHoldCause, "a late timeout held a frame")
        XCTAssertEqual(renderer.noteRenderHoldTimedOut(endedAt: endedAt, blockBegan: endedAt - .milliseconds(2500), now: endedAt + .milliseconds(12)), .held)
        XCTAssertEqual(managed.redrawHoldCause, .clear)
        XCTAssertNotNil(managed.redrawSettleFrame, "the frame on screen is held")
        try await waitUntil { !managed.isHoldingRedraw }

        let sentAt = ContinuousClock.now
        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44), at: sentAt)
        XCTAssertEqual(managed.redrawHoldCause, .resize)
        XCTAssertEqual(renderer.noteRenderHoldTimedOut(endedAt: .now, blockBegan: .now - .milliseconds(2500)), .extended)
        XCTAssertEqual(managed.redrawHoldCause, .resize, "the hold keeps its cause")
        XCTAssertEqual(renderer.noteRenderHoldTimedOut(endedAt: .now, blockBegan: .now - .milliseconds(2500)), .holding, "the caps moved twice")
        try await waitUntil { !managed.isHoldingRedraw }

        // The block's freeze is capped at 3 s in all: a timeout heard of after that holds nothing, and ends a hold
        // already up.
        let late = ContinuousClock.now
        XCTAssertEqual(
            renderer.noteRenderHoldTimedOut(
                endedAt: late, blockBegan: late - .milliseconds(2500), now: late + .milliseconds(501)
            ),
            .tooLate
        )
        XCTAssertNil(managed.redrawHoldCause, "a timeout past the 3 s freeze cap held a frame")
        fixture.session.noteClientSizeSent(.init(cols: 91, rows: 44), at: .now)
        XCTAssertEqual(managed.redrawHoldCause, .resize)
        XCTAssertEqual(
            renderer.noteRenderHoldTimedOut(
                endedAt: late, blockBegan: late - .milliseconds(2500), now: late + .milliseconds(501)
            ),
            .tooLate
        )
        try await waitUntil { !managed.isHoldingRedraw }

        // The freeze counts from the earlier of the block's begin and the hold's start: a hold that began 3.2 s
        // ago is labelled too late for a block that began just now.
        fixture.session.noteClientSizeSent(.init(cols: 92, rows: 44), at: .now - .milliseconds(3200))
        XCTAssertEqual(managed.redrawHoldCause, .resize)
        XCTAssertEqual(renderer.noteRenderHoldTimedOut(endedAt: .now, blockBegan: .now), .tooLate)
        try await waitUntil { !managed.isHoldingRedraw }

        managed.scrollToPosition(row: managed.scrollState.maxRow - 30, cellOffset: 0)
        XCTAssertEqual(renderer.noteRenderHoldTimedOut(endedAt: .now, blockBegan: .now - .milliseconds(2500)), .scrolledUp)
        XCTAssertNil(managed.redrawHoldCause, "a pane scrolled up held a frame")

        await fixture.session.shutdown()
    }

    /// A client size sent holds the focused pane's frame from the send, not from tmux's layout change a round trip
    /// later, which re-arms that hold to wait for the reprint, the pane's own resize not counting as output:
    /// `redraw.settled` logs the hold's start as 0 ms from the send, and the one output after the resize. The same
    /// size sent again (a claim of the active viewport) holds nothing. A pane that isn't focused starts no hold at
    /// the send, but still holds from its own layout change.
    func testAClientSizeSentHoldsTheFocusedPaneFromTheSend() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 20)
        // The output's last change reaches main up to a display frame later; it would count as the reprint's.
        try await Task.sleep(for: .milliseconds(100))
        let renderer = fixture.surface.renderer
        let managed = try XCTUnwrap(renderer.managedSurface)
        let store = VoiceMuxLogger.shared.store
        store.clear()

        let sentAt = ContinuousClock.now
        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44), at: sentAt)
        XCTAssertEqual(managed.redrawHoldCause, .resize, "the send held no frame")
        XCTAssertNotNil(managed.redrawSettleFrame, "the frame on screen is held")
        renderer.noteTmuxSize(columns: 90, rows: 44)
        XCTAssertEqual(managed.redrawHoldCause, .resize, "the layout change ended the hold")
        // The pane taking the size is its own change, not the reprint's; the reprint's first output follows.
        managed.terminalDidChange()
        managed.terminalDidChange()
        try await waitUntil { !managed.isHoldingRedraw }

        store.flush()
        let lines = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
        let settled = lines.filter { $0.contains(" redraw.settled ") }
        XCTAssertEqual(settled.count, 1, "the layout change started a second hold: \(settled)")
        XCTAssertTrue(settled.first?.contains("cause=resize") == true, "\(settled)")
        XCTAssertTrue(settled.first?.contains("from_send_ms=0") == true, "the hold didn't start at the send: \(settled)")
        XCTAssertTrue(settled.first?.contains("outputs=1 ") == true, "the pane's own resize counted as output: \(settled)")

        fixture.session.noteClientSizeSent(.init(cols: 90, rows: 44))
        XCTAssertNil(managed.redrawHoldCause, "a claim at the size tmux has held a frame")

        renderer.setFocused(false)
        fixture.session.noteClientSizeSent(.init(cols: 83, rows: 44))
        XCTAssertNil(managed.redrawHoldCause, "a pane that isn't focused held a frame at the send")
        renderer.noteTmuxSize(columns: 83, rows: 44)
        XCTAssertEqual(managed.redrawHoldCause, .resize, "a pane that isn't focused didn't hold over its layout change")
        try await waitUntil { !managed.isHoldingRedraw }

        await fixture.session.shutdown()
    }

    /// A recapture replaces the pane's rows with tmux's: its history and its screen, no more. Rows from before it
    /// left behind would show twice, as a line repeated where the replayed history meets them.
    func testARecaptureLeavesTmuxsRowsAndNoMore() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)

        try await refreshPane(fixture, token: 10, historyLines: 150)
        surface.refreshInteractionState()
        XCTAssertEqual(surface.scrollState.total, 150 + 44, "tmux's 150 history rows and its 44-row screen")

        try await refreshPane(fixture, token: 20, historyLines: 160)
        surface.refreshInteractionState()
        XCTAssertEqual(surface.scrollState.total, 160 + 44, "a second recapture replaces the first's rows too")

        await fixture.session.shutdown()
    }

    /// A pane keeps a long history: 6,000 printed lines stay scrollable, where the old 10 KB scrollback kept one
    /// or two thousand.
    func testAPaneKeepsMoreThanFiveThousandRowsOfHistory() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 6_000)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertGreaterThan(surface.scrollState.total, 6_000, "\(surface.scrollState)")
        await fixture.session.shutdown()
    }

    /// tmux rehydrates a pane whose size its terminal couldn't follow, which erases the pane's history and
    /// replays it. A viewport the user had scrolled up stays the same rows above the bottom instead of
    /// landing at the top, as does the position a reconnect restored; a pane at the bottom stays there.
    func testAPaneRefreshKeepsTheScrolledPosition() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)

        surface.restore(.rowsAboveBottom(30, cellOffset: 0))
        XCTAssertEqual(surface.scrollState.maxRow - surface.scrollState.offset, 30)
        try await refreshPane(fixture, token: 10, historyLines: 400)
        XCTAssertEqual(surface.scrollState.maxRow - surface.scrollState.offset, 30, "after a longer history")
        try await refreshPane(fixture, token: 20, historyLines: 150)
        XCTAssertGreaterThan(surface.scrollState.maxRow, 100, "the refresh replays the history")
        XCTAssertEqual(
            surface.scrollState.maxRow - surface.scrollState.offset, 30,
            "a refresh keeps the rows above the bottom instead of dropping to live output"
        )

        surface.scrollViewportToBottom()
        try await refreshPane(fixture, token: 30)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "at the bottom stays there")

        surface.restore(.rowsAboveBottom(30, cellOffset: 0))
        surface.sendInput("x")
        try await refreshPane(fixture, token: 40, historyLines: 300)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "typing since leaves it at the bottom")

        await fixture.session.shutdown()
    }

    /// A drag moves the pane's viewport as the scroll view moves, not on a later display link tick, so no
    /// frame shows the old rows while the scroll view has moved on.
    func testAViewportScrollMovesThePaneInTheSameTurn() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertEqual(surface.scrollRoute, .viewport)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)

        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let cellHeight = CGFloat(surface.controlSurface.currentSize().cell_height_px)
            / CGFloat(fixture.metrics.contentScale)
        XCTAssertGreaterThan(cellHeight, 0)

        scrollView.contentOffset.y -= 10.5 * cellHeight

        XCTAssertEqual(surface.scrollState.maxRow - surface.scrollState.offset, 11)
        XCTAssertEqual(surface.scrollState.cellOffset, 0.5, accuracy: 0.01)
        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// Output that brings a new slide while the keyboard moves slides the pane with the keyboard from where the rows
    /// are with the old slide: at the bottom of the history the output grew. Here the pane synchronizes with the
    /// frame that shows the output already on the renderer's layer, before the frame itself comes (held, as a frame
    /// whose contents reach main after its rows is): that synchronization brings the slide, and must move it with
    /// the keyboard rather than set it in one step.
    func testASlideASyncBringsAheadOfItsFrameMovesFromTheNewRowsAtTheOldSlide() async throws {
        let result = try await slideWithOutput(holdingFrames: true)
        XCTAssertEqual(result.moves.count, 1, "the slide moves with the keyboard: \(result.moves)")
        XCTAssertEqual(
            result.distance, Int(result.slide.rounded()),
            "from the history's new bottom, by the slide alone: \(result.moves)"
        )
    }

    /// The same with the frame bringing the slide, the order a frame whose rows and contents come in one step gives.
    func testASlideAFrameBringsMovesFromTheNewRowsAtTheOldSlide() async throws {
        let result = try await slideWithOutput(holdingFrames: false)
        XCTAssertEqual(result.moves.count, 1, "the slide moves with the keyboard: \(result.moves)")
        XCTAssertEqual(
            result.distance, Int(result.slide.rounded()),
            "from the history's new bottom, by the slide alone: \(result.moves)"
        )
    }

    /// A pane with a few lines under a cover that leaves 12 rows in view, then, while the keyboard moves, output that
    /// pushes rows into the history and the cursor under the cover. Gives the `pane.slideAnimated` lines logged, the
    /// first one's distance and the slide the pane ends at. `holdingFrames` holds the frames from the pane until it
    /// has synchronized with the one showing the output on the renderer's layer.
    private func slideWithOutput(
        holdingFrames: Bool
    ) async throws -> (moves: [Substring], distance: Int?, slide: CGFloat) {
        let settings = VoiceMuxLogSettings.shared
        let wasDetailed = settings.isDetailed
        settings.setDetailed(true)
        defer { settings.setDetailed(wasDetailed) }
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let cellHeight = CGFloat(surface.controlSurface.currentSize().cell_height_px)
            / CGFloat(fixture.metrics.contentScale)
        XCTAssertGreaterThan(cellHeight, 0)

        let few = (1...4).map { "%output %0 line \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(few.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        let height = container.bounds.height
        container.updateCover(
            height: height - 12 * cellHeight, visibleHeight: height, hiddenTop: 0, changedAt: CACurrentMediaTime()
        )
        container.layoutIfNeeded()
        XCTAssertEqual(surface.scrollState.maxRow, 0)
        XCTAssertEqual(scrollView.contentOffset.y, 0, "no slide yet")

        let held = HeldFrames()
        if holdingFrames { container.publishedFrameHop = { held.frames.append($0) } }
        let keyboard = CGRect(x: 0, y: 300, width: container.bounds.width, height: 300)
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboard),
            UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 5),
            UIResponder.keyboardAnimationCurveUserInfoKey: NSNumber(value: 7),
        ])
        defer {
            // Ends the move for the tests after this one.
            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboard.offsetBy(dx: 0, dy: 300)),
            ])
        }
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let more = (5...64).map { "%output %0 line \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(more.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        if holdingFrames {
            // The frame showing the output is on the renderer's layer, held from the pane, which then synchronizes.
            let layer = try XCTUnwrap(GhosttyIOSurfaceFrame.rendererLayer(in: surface.view.layer))
            try await waitUntil {
                let data = layer.value(forKey: GhosttyFrameRows.layerKey) as? Data
                return !held.frames.isEmpty
                    && (data.flatMap { try? GhosttyFrameRows($0) }?.scroll?.maxRow ?? 0) == surface.scrollState.maxRow
                    && surface.scrollState.maxRow > 0
            }
            container.setNeedsLayout()
            container.layoutIfNeeded()
            container.publishedFrameHop = { $0() }
            let frames = held.frames
            held.frames.removeAll()
            for frame in frames { frame() }
        }
        try await waitUntil { scrollView.contentOffset.y > scrollView.contentSize.height - scrollView.bounds.height }

        let bottom = scrollView.contentSize.height - scrollView.bounds.height
        XCTAssertGreaterThan(surface.scrollState.maxRow, 0, "the output pushed rows into the history")
        XCTAssertEqual(bottom, CGFloat(surface.scrollState.maxRow) * cellHeight, accuracy: 0.5)
        store.flush()
        let moves = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").filter { $0.contains(" pane.slideAnimated ") }
        let distance = moves.first?.split(separator: " ").first { $0.hasPrefix("distance=") }
            .flatMap { Int($0.dropFirst("distance=".count)) }
        let slide = scrollView.contentOffset.y - bottom
        container.removeFromSuperview()
        await fixture.session.shutdown()
        return (moves, distance, slide)
    }

    /// Under a finger resting at the bottom, the lines under it stay while output comes (the user's choice): Ghostty's
    /// viewport, which follows new output by itself, goes back to the row the finger held. The finger's next move goes
    /// on from that row, with no step of the picture by the lines that came (the scroll soak's jitter under a drag).
    func testAFingerAtTheBottomHoldsItsRowsAndMovesOnFromThem() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let cellHeight = CGFloat(surface.controlSurface.currentSize().cell_height_px)
            / CGFloat(fixture.metrics.contentScale)
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)
        let bottomBefore = surface.scrollState.maxRow

        container.scrollViewWillBeginDragging(scrollView)
        let output = (1...3).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        surface.terminalDidChange()
        XCTAssertEqual(surface.scrollState.maxRow, bottomBefore + 3)
        XCTAssertEqual(surface.scrollState.offset, bottomBefore, "the output took the rows under the finger up")

        scrollView.contentOffset.y -= 0.5 * cellHeight

        XCTAssertEqual(
            surface.scrollState.maxRow - surface.scrollState.offset, 4,
            "half a row up from the row the finger held, the 3 new lines still below"
        )
        XCTAssertEqual(surface.scrollState.cellOffset, 0.5, accuracy: 0.01)
        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// Output reaches Ghostty's state before the frame that shows it: the drag's document still ends where it did, at
    /// the finger, when the rows come. The rows under the finger still hold, instead of the viewport following the
    /// output to the bottom by the rows the document doesn't have yet.
    func testAFingerHoldsItsRowsWhenOutputComesBeforeTheFrameThatShowsIt() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let bottom = surface.scrollState
        XCTAssertEqual(bottom.offset, bottom.maxRow)

        container.scrollViewWillBeginDragging(scrollView)
        _ = surface.rendererShowedFrame(scroll: bottom)
        let output = (1...3).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        // The frame on screen is still the one from before the output.
        _ = surface.rendererShowedFrame(scroll: bottom)
        surface.terminalDidChange()

        XCTAssertEqual(surface.scrollState.maxRow, bottom.maxRow + 3)
        XCTAssertEqual(surface.scrollState.offset, bottom.maxRow, "the viewport followed the output")
        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// Under load the first frame to carry its scroll state can be one drawn before the history came in, shown only
    /// once a finger is down. The drag's document doesn't shrink to that frame's one screen: the scroll view's
    /// offset was clamped to the top and the viewport went to row 0 of the history.
    func testAFrameFromBeforeTheHistoryDoesntShrinkADragsDocument() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let bottom = surface.scrollState
        XCTAssertEqual(bottom.offset, bottom.maxRow)
        let offsetY = scrollView.contentOffset.y
        XCTAssertGreaterThan(offsetY, 0)

        container.scrollViewWillBeginDragging(scrollView)
        let output = (1...3).map { "%output %0 more \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        let len = bottom.len
        _ = surface.rendererShowedFrame(scroll: GhosttySurfaceScrollState(total: len, offset: 0, len: len, cellOffset: 0))
        surface.terminalDidChange()

        XCTAssertEqual(scrollView.contentOffset.y, offsetY, accuracy: 0.5, "the document shrank to the old frame")
        XCTAssertEqual(surface.scrollState.offset, bottom.maxRow, "the viewport left the rows under the finger")
        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// Scrolling to the bottom while the pane is still scrolling lands there at once, instead of the scroll
    /// still in flight carrying the viewport back up on its next frame.
    func testScrollingToTheBottomStopsAScrollInFlight() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)

        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let bottomOffsetY = scrollView.contentOffset.y
        XCTAssertGreaterThan(bottomOffsetY, 0)

        // A drag that let go and is still moving up the history.
        scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
        scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffsetY / 2), animated: true)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertLessThan(surface.scrollState.offset, surface.scrollState.maxRow, "the scroll is under way")

        surface.scrollViewportToBottom()
        XCTAssertEqual(scrollView.contentOffset.y, bottomOffsetY, accuracy: 0.5, "the scroll view shows the bottom")

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the old scroll doesn't carry it back up")
        XCTAssertEqual(scrollView.contentOffset.y, bottomOffsetY, accuracy: 0.5)
        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// The ↓ button leaves the pane no kept place, so a later full clear has none to put back. Stopping the
    /// pane's scroll on the way down (`GhosttyPaneScrollContainerView.stopViewportScroll`) ends it as a rest,
    /// which used to keep the place the button was leaving. A drag that comes to rest above the bottom still
    /// keeps its place.
    func testTheScrollToBottomButtonLeavesNoKeptPlace() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        let container = GhosttyPaneScrollContainerView(frame: fixture.surface.renderer.view.bounds)
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        let scrollView = try XCTUnwrap(
            container.subviews.first { type(of: $0) == UIScrollView.self } as? UIScrollView
        )
        let bottomOffsetY = scrollView.contentOffset.y
        XCTAssertGreaterThan(bottomOffsetY, 0)

        // A drag up the history, let go with no fling.
        scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
        scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffsetY / 2), animated: false)
        scrollView.delegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: false)
        XCTAssertGreaterThan(surface.scrollState.rowsAboveBottom, 0, "the drag didn't scroll the pane up")
        XCTAssertNotNil(surface.scrolledAnchor, "a drag at rest above the bottom kept no place")

        surface.scrollViewportToBottom()
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the ↓ button didn't reach the bottom")
        XCTAssertNil(surface.scrolledAnchor, "the ↓ button kept the place it left: \(String(describing: surface.scrolledAnchor))")

        // The same with the scroll still in flight when the button is tapped.
        scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
        scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffsetY / 3), animated: false)
        scrollView.delegate?.scrollViewDidEndDragging?(scrollView, willDecelerate: false)
        XCTAssertNotNil(surface.scrolledAnchor)
        scrollView.delegate?.scrollViewWillBeginDragging?(scrollView)
        scrollView.setContentOffset(CGPoint(x: 0, y: bottomOffsetY / 4), animated: true)
        try await Task.sleep(for: .milliseconds(50))
        surface.scrollViewportToBottom()
        XCTAssertNil(surface.scrolledAnchor, "the ↓ button during a scroll kept a place")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)
        XCTAssertNil(surface.scrolledAnchor, "the stopped scroll's end kept a place after the ↓ button")

        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// A pane coming back on screen gets a new container, which starts with no size; the pane stays at the
    /// bottom it was anchored to.
    func testAPaneShownInANewContainerStaysAtTheBottom() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        try await fillScrollback(fixture, lines: 200)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        surface.scrollViewportToBottom()
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow)

        let container = GhosttyPaneScrollContainerView()
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: CGFloat(fixture.metrics.contentScale),
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.layoutIfNeeded()
        container.frame = fixture.surface.renderer.view.bounds
        container.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        surface.refreshInteractionState()
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "the pane left its bottom")

        try await fillScrollback(fixture, lines: 50)
        surface.refreshInteractionState()
        XCTAssertEqual(surface.scrollState.offset, surface.scrollState.maxRow, "new output didn't keep it at the bottom")
        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    /// A switch to a pane that hasn't drawn yet shows the frame it holds, not the fill over a renderer with no
    /// picture: until its first frame the pane's renderer counts as unavailable (`screenSurface`).
    func testASwitchsHeldFrameShowsOverAPaneThatHasNotDrawn() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.session.handleStateForTesting(.ready)
        let surface = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        surface.finishRendererReplacement(isAvailable: false)
        let bounds = fixture.surface.renderer.view.bounds
        let scale = CGFloat(fixture.metrics.contentScale)
        let held = UIGraphicsImageRenderer(
            size: bounds.size, format: { let format = UIGraphicsImageRendererFormat(); format.scale = scale; return format }()
        ).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: bounds.size))
        }
        surface.beginRedrawSettle(.paneSwitch) { held.cgImage }

        let container = GhosttyPaneScrollContainerView()
        fixture.window.addSubview(container)
        container.update(
            surface: surface,
            displayScale: scale,
            submitRouteForwardedMouseScroll: nil,
            submitRouteForwardedMousePosition: nil
        )
        container.frame = bounds
        container.layoutIfNeeded()

        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
            context.cgContext.translateBy(x: -point.x, y: -point.y)
            container.layer.render(in: context.cgContext)
        }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(cgColor: try XCTUnwrap(Self.color(of: pixel))).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        XCTAssertGreaterThan(red, 0.9, "the switch's held frame didn't show over the pane yet to draw")
        XCTAssertLessThan(green, 0.1)

        container.removeFromSuperview()
        await fixture.session.shutdown()
    }

    private static func color(of image: UIImage) -> CGColor? {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let cgImage = image.cgImage,
              let context = CGContext(
                  data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGColor(
            srgbRed: CGFloat(bytes[0]) / 255, green: CGFloat(bytes[1]) / 255, blue: CGFloat(bytes[2]) / 255, alpha: 1
        )
    }

    /// Answers a refresh of pane 0 as tmux 3.1 does: its state, the history, then empty replies for the
    /// rest of the group (screen, pending output).
    private func refreshPane(_ fixture: NativeFixture, token: Int, historyLines: Int = 200) async throws {
        let before = try XCTUnwrap(fixture.surface.renderer.managedSurface).scrollState
        fixture.session.controller.refreshPaneForTesting(TmuxPaneID(0))
        await drain(fixture.session.controller)
        let state = "%0;83;44;0;43;1;block;;0;0;4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;\(historyLines);0;43;8;sh;/"
        let history = (1...historyLines).map { "line \($0)" }.joined(separator: "\n")
        let replies = [state, history, "", "", ""].enumerated().map { index, body in
            let number = token + index
            return "%begin \(number) \(number) 1\n" + (body.isEmpty ? "" : body + "\n") + "%end \(number) \(number) 1\n"
        }.joined()
        fixture.session.controller.pump(Data(replies.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        // Waits for the pane's own change to arrive (coalesced to a frame, `TmuxPaneChangeCoalescer`) rather than
        // reading the state first, which would leave that change nothing to restore.
        try await waitUntil { managed.scrollState.total != before.total }
    }

    private func fillScrollback(_ fixture: NativeFixture, lines: Int) async throws {
        let output = (1...lines).map { "%output %0 line \($0)\\015\\012\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        for _ in 0..<3 { await drain(fixture.session.controller) }
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        try await waitUntil {
            managed.refreshInteractionState()
            return managed.scrollState.total > UInt64(lines)
        }
    }

    /// Past its fail deadline a first frame that never came is a broken renderer: the pane fails, to be repaired,
    /// and a frame after that can't make it ready.
    func testInitialFrameTimeoutIsRepairableAndCannotBeErasedByLatePublication() async throws {
        let fixture = try await makeNativeFixture(attach: false)
        defer { fixture.window.isHidden = true }
        fixture.surface.renderer.firstFrameTimeouts = Self.shortFirstFrameTimeouts
        fixture.surface.renderer.suppressFirstPublicationForTesting = true
        fixture.window.rootViewController?.view.addSubview(fixture.surface.renderer.view)
        fixture.window.isHidden = false
        try await waitUntil {
            if case .failed = fixture.surface.renderer.presentation { return true }
            return false
        }
        let failure = fixture.surface.renderer.presentation
        XCTAssertFalse(try XCTUnwrap(fixture.surface.renderer.managedSurface).rendererIsAvailable)
        fixture.surface.renderer.suppressFirstPublicationForTesting = false
        _ = fixture.surface.renderer.managedSurface?.controlSurface.requestFrame()
        await drain(fixture.session.controller)
        XCTAssertEqual(fixture.surface.renderer.presentation, failure)
        await fixture.session.shutdown()
    }

    /// A first frame later than the slow deadline, as on a busy device, keeps the pane waiting, not failed: it asks
    /// for a frame again, and the frame that comes before the fail deadline makes it ready.
    func testAFirstFrameAfterTheSlowDeadlineButBeforeTheFailDeadlineEndsReady() async throws {
        let fixture = try await makeNativeFixture(attach: false)
        defer { fixture.window.isHidden = true }
        fixture.surface.renderer.firstFrameTimeouts = .init(slow: .milliseconds(200), retry: .milliseconds(100), fail: .seconds(10))
        fixture.surface.renderer.suppressFirstPublicationForTesting = true
        fixture.window.rootViewController?.view.addSubview(fixture.surface.renderer.view)
        fixture.window.isHidden = false
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(fixture.surface.renderer.presentation, .awaitingFrame, "a late first frame failed the pane")

        // No frame is asked for here: the pane's own retry brings it.
        fixture.surface.renderer.suppressFirstPublicationForTesting = false
        try await waitUntil { fixture.surface.renderer.presentation == .ready }
        XCTAssertTrue(try XCTUnwrap(fixture.surface.renderer.managedSurface).rendererIsAvailable)
        await fixture.session.shutdown()
    }

    /// Deadlines short enough for a test to see a first frame fail.
    private static let shortFirstFrameTimeouts = TerminalPaneRenderer.FirstFrameTimeouts(
        slow: .milliseconds(200), retry: .milliseconds(100), fail: .milliseconds(600)
    )

    func testReplacementUsesResizeArrivingDuringNativeUnregister() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        var results: [TerminalPaneRenderer.RendererReplacementResult] = []
        fixture.surface.renderer.replaceRenderer(
            baseConfig: fixture.runtime.makeTmuxBaseSurfaceConfig(),
            metrics: fixture.metrics, theme: .voicemuxDark
        ) { results.append($0) }
        let resized = try XCTUnwrap(fixture.measurement.displayMetrics(columns: 80, rows: 30))
        // Unregister acknowledgement is dispatched asynchronously. This update
        // arrives before installation, without relying on a timing sleep.
        XCTAssertTrue(fixture.surface.renderer.updateDisplay(metrics: resized))
        try await waitUntil { !results.isEmpty }
        XCTAssertEqual(results, [.replaced])
        XCTAssertEqual(fixture.surface.renderer.managedSurface?.controlSurface.currentSize().width_px, resized.pixelWidth)
        XCTAssertEqual(fixture.surface.renderer.managedSurface?.controlSurface.currentSize().height_px, resized.pixelHeight)
        XCTAssertEqual(fixture.surface.renderer.presentation, .ready)
        await fixture.session.shutdown()
    }

    func testReplacementAcceptsResizeWhileWaitingForFirstFrame() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.surface.renderer.suppressReplacementPublicationForTesting = true
        var results: [TerminalPaneRenderer.RendererReplacementResult] = []
        fixture.surface.renderer.replaceRenderer(
            baseConfig: fixture.runtime.makeTmuxBaseSurfaceConfig(),
            metrics: fixture.metrics, theme: .voicemuxDark
        ) { results.append($0) }
        try await waitUntil { fixture.surface.renderer.isAwaitingReplacementFrameForTesting }
        XCTAssertFalse(try XCTUnwrap(fixture.surface.renderer.managedSurface).rendererIsAvailable)
        let resized = try XCTUnwrap(fixture.measurement.displayMetrics(columns: 80, rows: 30))
        XCTAssertTrue(fixture.surface.renderer.updateDisplay(metrics: resized))
        fixture.surface.renderer.suppressReplacementPublicationForTesting = false
        XCTAssertTrue(try XCTUnwrap(fixture.surface.renderer.managedSurface).controlSurface.requestFrame())
        try await waitUntil { !results.isEmpty }
        let layer = try XCTUnwrap(GhosttyIOSurfaceFrame.rendererLayer(in: fixture.surface.renderer.view.layer))
        let dimensions = try XCTUnwrap(GhosttyIOSurfaceFrame.dimensions(in: layer))
        XCTAssertEqual(dimensions.width, Int(resized.pixelWidth))
        XCTAssertEqual(dimensions.height, Int(resized.pixelHeight))
        XCTAssertEqual(results, [.replaced])
        XCTAssertEqual(fixture.surface.renderer.presentation, .ready)
        await fixture.session.shutdown()
    }

    func testReplacementDeadlinePausesWhenDetachedBackgroundedOrHidden() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        // Each pause below outlasts the whole deadline.
        fixture.surface.renderer.firstFrameTimeouts = .init(slow: .milliseconds(500), retry: .milliseconds(250), fail: .seconds(2))
        fixture.surface.renderer.suppressReplacementPublicationForTesting = true
        var results: [TerminalPaneRenderer.RendererReplacementResult] = []
        fixture.surface.renderer.replaceRenderer(
            baseConfig: fixture.runtime.makeTmuxBaseSurfaceConfig(),
            metrics: fixture.metrics, theme: .voicemuxDark
        ) { results.append($0) }
        try await waitUntil { fixture.surface.renderer.isAwaitingReplacementFrameForTesting }
        fixture.surface.renderer.view.removeFromSuperview()
        try await Task.sleep(for: .milliseconds(2100))
        XCTAssertTrue(results.isEmpty, "detached time must not consume the first-frame deadline")
        fixture.surface.renderer.setSceneActive(false)
        fixture.window.rootViewController?.view.addSubview(fixture.surface.renderer.view)
        try await Task.sleep(for: .milliseconds(2100))
        XCTAssertTrue(results.isEmpty, "background time must not consume the first-frame deadline")
        fixture.surface.renderer.setPresented(false)
        fixture.surface.renderer.setSceneActive(true)
        try await Task.sleep(for: .milliseconds(2100))
        XCTAssertTrue(results.isEmpty, "an unselected window must not consume the first-frame deadline")
        XCTAssertEqual(fixture.surface.renderer.presentation, .awaitingFrame)
        fixture.surface.renderer.suppressReplacementPublicationForTesting = false
        fixture.surface.renderer.setPresented(true)
        try await waitUntil { !results.isEmpty }
        XCTAssertEqual(results, [.replaced])
        XCTAssertEqual(fixture.surface.renderer.presentation, .ready)
        await fixture.session.shutdown()
    }

    func testFailureWhileAwaitingReplacementCannotBecomeSuccess() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        fixture.surface.renderer.suppressReplacementPublicationForTesting = true
        var results: [TerminalPaneRenderer.RendererReplacementResult] = []
        fixture.surface.renderer.replaceRenderer(
            baseConfig: fixture.runtime.makeTmuxBaseSurfaceConfig(),
            metrics: fixture.metrics, theme: .voicemuxDark
        ) { results.append($0) }
        try await waitUntil { fixture.surface.renderer.isAwaitingReplacementFrameForTesting }
        let recoveryImage = try XCTUnwrap(fixture.surface.renderer.managedSurface?.rendererRecoverySnapshot)
        fixture.surface.renderer.reportRendererFailure()
        XCTAssertTrue(fixture.surface.renderer.managedSurface?.rendererRecoverySnapshot === recoveryImage,
                      "failed replacement pixels must not replace the last successful frame")
        XCTAssertEqual(results, [.failed])
        fixture.surface.renderer.suppressReplacementPublicationForTesting = false
        _ = fixture.surface.renderer.managedSurface?.controlSurface.requestFrame()
        await drain(fixture.session.controller)
        guard case .failed = fixture.surface.renderer.presentation else {
            await fixture.session.shutdown()
            return XCTFail("a later publication must not erase the renderer failure")
        }
        XCTAssertFalse(try XCTUnwrap(fixture.surface.renderer.managedSurface).rendererIsAvailable)
        XCTAssertEqual(results, [.failed], "one failure settles the attempt exactly once")
        await fixture.session.shutdown()
    }

    func testRetiredRendererCallbackCannotFailReplacementAndCloseSettlesWait() async throws {
        let fixture = try await makeNativeFixture()
        defer { fixture.window.isHidden = true }
        let retiredFailure = fixture.surface.renderer.rendererFailureCallbackForTesting()
        fixture.surface.renderer.suppressReplacementPublicationForTesting = true
        var results: [TerminalPaneRenderer.RendererReplacementResult] = []
        fixture.surface.renderer.replaceRenderer(
            baseConfig: fixture.runtime.makeTmuxBaseSurfaceConfig(),
            metrics: fixture.metrics, theme: .voicemuxDark
        ) { results.append($0) }
        try await waitUntil { fixture.surface.renderer.isAwaitingReplacementFrameForTesting }
        retiredFailure()
        XCTAssertTrue(results.isEmpty, "queued health events belong to the retired renderer")
        await fixture.session.shutdown()
        XCTAssertEqual(results, [.failed], "close must settle the frame wait")
        XCTAssertNil(fixture.surface.renderer.rawSurface)
        retiredFailure()
        XCTAssertEqual(results, [.failed])
    }

    func testNeverPresentedPaneCanPublishPickerPreviewWithoutEnablingInput() async throws {
        let fixture = try await makeNativeFixture(attach: false)
        defer { fixture.window.isHidden = true }
        fixture.surface.renderer.setPresented(false)
        let managed = try XCTUnwrap(fixture.surface.renderer.managedSurface)
        XCTAssertFalse(managed.rendererIsAvailable)
        let preview = await fixture.surface.renderer.capturePickerFrame(
            columns: 83, rows: 44, sourceRect: CGRect(x: 0, y: 0, width: 200, height: 120)
        )
        XCTAssertNotNil(preview)
        XCTAssertEqual(fixture.surface.renderer.presentation, .pending)
        XCTAssertFalse(managed.rendererIsAvailable)
        await fixture.session.shutdown()
    }

    /// A session the root doesn't show keeps its pane live but draws nothing; showing it draws the
    /// active pane.
    func testASessionThatIsNotShownDrawsNoPane() async throws {
        let fixture = try await makeNativeFixture(attach: false)
        defer { fixture.window.isHidden = true }
        fixture.session.setSelected(false)
        fixture.window.rootViewController?.view.addSubview(fixture.surface.renderer.view)
        fixture.window.isHidden = false

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(fixture.surface.renderer.presentation, .awaitingFrame)
        XCTAssertEqual(fixture.session.presentation(for: 0), .awaitingFrame)

        fixture.session.setSelected(true)
        try await waitUntil { fixture.surface.renderer.presentation == .ready }
        await fixture.session.shutdown()
    }

    func testDelayedInitialCreationAppliesCurrentViewportAndThemeBeforeReady() async throws {
        let fixture = try await makeDelayedNativeFixture()
        let latest = TmuxSessionController.TopologySnapshot(
            sessionName: "main",
            windows: [.init(id: 0, name: "test", active: true, zoomed: false,
                            width: 80, height: 30, activePaneID: 0)],
            panes: [.init(id: 0, windowID: 0, x: 0, y: 0, width: 80, height: 30,
                          currentCommand: "", currentPath: "", phase: .live)],
            activeWindowID: 0
        )
        fixture.session.handleTopology(latest)
        fixture.theme.value = .voicemuxLight
        fixture.deliver()
        let admitted = try XCTUnwrap(fixture.session.surfacesByPaneID[0])
        XCTAssertTrue(admitted === fixture.surface)
        let expected = try XCTUnwrap(fixture.measurement.displayMetrics(columns: 80, rows: 30))
        let managed = admitted.screenSurface(id: UUID())
        XCTAssertEqual(managed.controlSurface.currentSize().width_px, expected.pixelWidth)
        XCTAssertEqual(managed.controlSurface.currentSize().height_px, expected.pixelHeight)
        XCTAssertEqual(admitted.renderer.view.backgroundColor, TerminalTheme.voicemuxLight.terminalBackgroundUIColor)
        XCTAssertEqual(admitted.renderer.presentation, .pending)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(admitted.renderer.view)
        window.isHidden = false
        defer { window.isHidden = true }
        try await waitUntil { admitted.renderer.presentation == .ready }
        await fixture.session.shutdown()
    }

    func testDelayedCreationAfterRemovalClosesUnadmittedRenderer() async throws {
        let fixture = try await makeDelayedNativeFixture()
        fixture.session.handleTopology(emptySnapshot())
        fixture.deliver()
        try await waitUntil { fixture.surface.renderer.rawSurface == nil }
        XCTAssertTrue(fixture.session.surfacesByPaneID.isEmpty)
        XCTAssertTrue(fixture.session.creatingPaneIDsForTesting.isEmpty)
        await fixture.session.shutdown()
    }

    func testShutdownDrainsDelayedRegisteredCreationWithoutAdmittingIt() async throws {
        let fixture = try await makeDelayedNativeFixture()
        let shutdown = Task { await fixture.session.shutdown() }
        await drain(fixture.session.controller)
        fixture.deliver()
        await shutdown.value
        XCTAssertNil(fixture.surface.renderer.rawSurface)
        XCTAssertTrue(fixture.session.surfacesByPaneID.isEmpty)
        XCTAssertTrue(fixture.session.creatingPaneIDsForTesting.isEmpty)
    }

    /// Ghostty requires the app to outlive every surface, and the screen model frees the app once the
    /// session's shutdown returns, so the shutdown waits until a renderer it turned away after it
    /// began is freed.
    func testShutdownWaitsForARendererRejectedAfterItBegan() async throws {
        let gate = CloseGate()
        let fixture = try await makeDelayedNativeFixture(closeGate: gate)
        let shutdown = Task {
            await fixture.session.shutdown()
            gate.record("shut down")
        }
        await drain(fixture.session.controller)
        fixture.deliver()
        try await waitUntil { gate.heldCount == 1 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(gate.log, [], "the shutdown returned before the rejected renderer was freed")

        gate.release()
        await shutdown.value
        XCTAssertEqual(gate.log, ["closed", "shut down"])
        XCTAssertNil(fixture.surface.renderer.rawSurface)
    }

    /// A renderer still closing because its pane left is freed before the shutdown returns.
    func testShutdownWaitsForTheRendererOfAPaneThatLeft() async throws {
        let gate = CloseGate()
        let fixture = try await makeNativeFixture(attach: false, closeGate: gate)
        fixture.session.handlePaneRemovedForTesting(0)
        try await waitUntil { gate.heldCount == 1 }
        let shutdown = Task {
            await fixture.session.shutdown()
            gate.record("shut down")
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(gate.log, [], "the shutdown returned before the pane's renderer was freed")

        gate.release()
        await shutdown.value
        XCTAssertEqual(gate.log, ["closed", "shut down"])
        XCTAssertNil(fixture.surface.renderer.rawSurface)
    }

    private final class ThemeBox {
        var value = TerminalTheme.voicemuxDark
    }

    /// Holds renderer unregistrations back until released, and logs each close as its surface is
    /// about to be freed.
    @MainActor
    private final class CloseGate {
        private(set) var log: [String] = []
        private var holds = true
        private var held: [() -> Void] = []

        var heldCount: Int { held.count }

        func record(_ event: String) {
            log.append(event)
        }

        func pass(_ deliver: @escaping () -> Void) {
            if holds { held.append(deliver) } else { deliver() }
        }

        func release() {
            holds = false
            let released = held
            held.removeAll()
            released.forEach { $0() }
        }
    }

    /// The controller's fence, with its unregistration answers passed through a `CloseGate`.
    @MainActor
    private final class HeldCloseFence: TerminalPaneRendererFence {
        private let base: any TerminalPaneRendererFence
        private let gate: CloseGate

        init(base: any TerminalPaneRendererFence, gate: CloseGate) {
            self.base = base
            self.gate = gate
        }

        func registerRenderer(
            _ surface: ghostty_terminal_surface_t,
            completion: @escaping @MainActor @Sendable (Result<Void, any Error>) -> Void
        ) {
            base.registerRenderer(surface, completion: completion)
        }

        func unregisterRenderer(
            _ surface: ghostty_terminal_surface_t,
            completion: @escaping @MainActor @Sendable () -> Void
        ) {
            base.unregisterRenderer(surface) { [gate] in
                gate.pass {
                    gate.record("closed")
                    completion()
                }
            }
        }
    }

    private static func fence(
        _ fence: any TerminalPaneRendererFence,
        heldBy gate: CloseGate?
    ) -> any TerminalPaneRendererFence {
        gate.map { HeldCloseFence(base: fence, gate: $0) } ?? fence
    }

    private struct DelayedNativeFixture {
        let runtime: GhosttyKitRuntime
        let session: TmuxTerminalSession
        let surface: TmuxPaneSurface
        let measurement: GhosttyTerminalViewportMeasurement
        let theme: ThemeBox
        let deliver: () -> Void
    }

    private func makeDelayedNativeFixture(closeGate: CloseGate? = nil) async throws -> DelayedNativeFixture {
        let runtime = try GhosttyKitRuntime()
        let theme = ThemeBox()
        var created: TmuxPaneSurface?
        var deliver: (() -> Void)?
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { theme.value },
            createPaneSurface: { app, controller, terminal, config, metrics, paneTheme, failure, completion in
                TmuxPaneSurface.create(
                    app: app, controller: controller, terminal: terminal, baseConfig: config,
                    metrics: metrics, theme: paneTheme, onRendererFailure: failure,
                    wrapFence: { Self.fence($0, heldBy: closeGate) }
                ) { result in
                    if case .success(let surface) = result { created = surface }
                    deliver = { completion(result) }
                }
            }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await hydrateNativePane(in: session)
        XCTAssertEqual(session.creatingPaneIDsForTesting, [0])
        return DelayedNativeFixture(
            runtime: runtime, session: session, surface: try XCTUnwrap(created),
            measurement: measurement, theme: theme, deliver: try XCTUnwrap(deliver)
        )
    }

    private struct NativeFixture {
        let runtime: GhosttyKitRuntime
        let session: TmuxTerminalSession
        let surface: TmuxPaneSurface
        let measurement: GhosttyTerminalViewportMeasurement
        let metrics: GhosttySurfaceDisplayMetrics
        let window: UIWindow
    }

    private func makeNativeFixture(
        attach: Bool = true,
        closeGate: CloseGate? = nil
    ) async throws -> NativeFixture {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { app, controller, terminal, config, metrics, paneTheme, failure, completion in
                TmuxPaneSurface.create(
                    app: app, controller: controller, terminal: terminal, baseConfig: config,
                    metrics: metrics, theme: paneTheme, onRendererFailure: failure,
                    wrapFence: { Self.fence($0, heldBy: closeGate) },
                    completion: completion
                )
            }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await hydrateNativePane(in: session)
        let surface = try XCTUnwrap(session.surfacesByPaneID[0])
        // A clear fed through the controller crosses to main within the app's limit with main idle, but a loaded
        // simulator's main can take longer; the limit's own tests put it back.
        surface.renderer.clearHopLimit = .seconds(1)
        let managed = surface.screenSurface(id: UUID())
        XCTAssertFalse(managed.rendererIsAvailable, "native allocation alone must not enable input")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.rootViewController = UIViewController()
        if attach {
            window.rootViewController?.view.addSubview(surface.renderer.view)
            window.isHidden = false
            try await waitUntil { surface.renderer.presentation == .ready }
        }
        return NativeFixture(
            runtime: runtime, session: session, surface: surface, measurement: measurement,
            metrics: try XCTUnwrap(measurement.displayMetrics(columns: 83, rows: 44)), window: window
        )
    }

    private func hydrateNativePane(in session: TmuxTerminalSession) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) {
                continuation.resume(with: $0)
            }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        let hydration = (5...9).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for native presentation")
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    private func makeSession(runtime: GhosttyKitRuntime) -> TmuxTerminalSession {
        TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { _, _, _, _, _, _, _, _ in
                XCTFail("topology alone must not create a pane renderer")
            }
        )
    }

    private func snapshot(
        phase: TmuxSessionController.PaneInfo.Phase
    ) -> TmuxSessionController.TopologySnapshot {
        .init(
            sessionName: "session",
            windows: [window(activePaneID: 10)],
            panes: [pane(id: 10, phase: phase)],
            activeWindowID: 1
        )
    }

    private func twoPaneSnapshot(
        activePaneID: TmuxPaneID,
        zoomed: Bool = true
    ) -> TmuxSessionController.TopologySnapshot {
        .init(
            sessionName: "session",
            windows: [window(activePaneID: activePaneID, zoomed: zoomed)],
            panes: [pane(id: 10, phase: .live), pane(id: 11, phase: .live)],
            activeWindowID: 1
        )
    }

    private func crossWindowSnapshot(
        activeWindowID: TmuxWindowID,
        targetActivePaneID: TmuxPaneID
    ) -> TmuxSessionController.TopologySnapshot {
        .init(
            sessionName: "session",
            windows: [
                window(id: 1, active: activeWindowID == 1, activePaneID: 10),
                window(
                    id: 2,
                    active: activeWindowID == 2,
                    activePaneID: targetActivePaneID,
                    zoomed: false
                ),
            ],
            panes: [
                pane(id: 10, windowID: 1, phase: .live),
                pane(id: 20, windowID: 2, phase: .live),
                pane(id: 21, windowID: 2, phase: .live),
            ],
            activeWindowID: activeWindowID
        )
    }

    private func emptySnapshot() -> TmuxSessionController.TopologySnapshot {
        .init(sessionName: "session", windows: [], panes: [], activeWindowID: nil)
    }

    private func window(
        id: TmuxWindowID = 1,
        active: Bool = true,
        activePaneID: TmuxPaneID,
        zoomed: Bool = true
    ) -> TmuxSessionController.WindowInfo {
        .init(
            id: id,
            name: "",
            active: active,
            zoomed: zoomed,
            width: 80,
            height: 24,
            activePaneID: activePaneID
        )
    }

    private func pane(
        id: TmuxPaneID,
        windowID: TmuxWindowID = 1,
        phase: TmuxSessionController.PaneInfo.Phase
    ) -> TmuxSessionController.PaneInfo {
        .init(
            id: id,
            windowID: windowID,
            x: 0,
            y: 0,
            width: 80,
            height: 24,
            currentCommand: "",
            currentPath: "",
            phase: phase
        )
    }
}

/// Frames held from a pane, in the order they came.
@MainActor
private final class HeldFrames {
    var frames: [() -> Void] = []
}
