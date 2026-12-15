import Foundation
import GhosttyKit
import XCTest

@testable import VoiceMux

@MainActor
final class TmuxScreenModelForegroundActiveCheckTests: XCTestCase {
    func testInitialConnectWaitsForMeasuredViewport() async throws {
        let target = makeTarget()
        let transport = ForegroundInactiveTransport(isActive: true)
        var transportFactoryCallCount = 0
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in
                transportFactoryCallCount += 1
                return transport
            },
            onRuntimeStateChange: { _ in }
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }

        // Today's size, so the viewport is the measured one.
        model.tallScreenEnabled = false
        XCTAssertEqual(transportFactoryCallCount, 1)
        try await Task.sleep(for: .milliseconds(80))
        let didStartBeforeViewport = await transport.didStart()
        XCTAssertFalse(didStartBeforeViewport)

        model.terminalScreenAdapter.prepareInitialViewport(
            size: CGSize(width: 420, height: 756),
            scale: 3
        )

        try await waitUntil("transport did not start after viewport report") {
            await transport.didStart()
        }
        let viewport = await transport.startedViewport()
        XCTAssertNotNil(viewport)
        XCTAssertNotEqual(viewport, .default)
        XCTAssertEqual(viewport?.pixelWidth, 1260)
        XCTAssertEqual(viewport?.pixelHeight, 2268)
        let measuredViewport = try XCTUnwrap(viewport)
        let measuredSize = TmuxSessionController.ClientSize(
            cols: UInt32(measuredViewport.columns),
            rows: UInt32(measuredViewport.rows)
        )
        XCTAssertEqual(model.carriedClientSize, measuredSize)
        XCTAssertFalse(
            model.submitClientSizeIfChanged(measuredSize),
            "the measured pre-connect grid must seed the screen-model authority"
        )
        await model.stop()
    }

    func testStopBeforeViewportClosesClaimedTransportExactlyOnce() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        var transportFactoryCallCount = 0
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in
                transportFactoryCallCount += 1
                return transport
            },
            onRuntimeStateChange: { _ in }
        )

        XCTAssertEqual(transportFactoryCallCount, 1)
        let didStart = await transport.didStart()
        XCTAssertFalse(didStart)

        await model.stop()
        await model.stop()

        let closeDispositions = await transport.closeDispositions()
        XCTAssertEqual(closeDispositions, [.reusable])
    }

    func testScreenModelRejectsRepeatedGridUnlessViewportClaimRequested() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            initialClientSize: Self.initialClientSize
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }

        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        XCTAssertEqual(model.carriedClientSize, Self.initialClientSize)
        XCTAssertFalse(model.submitClientSizeIfChanged(Self.initialClientSize))
        XCTAssertTrue(model.submitClientSizeIfChanged(
            Self.initialClientSize,
            claimActiveViewport: true
        ))
        XCTAssertEqual(model.carriedClientSize, Self.initialClientSize)

        let changed = TmuxSessionController.ClientSize(cols: 52, rows: 31)
        XCTAssertTrue(model.submitClientSizeIfChanged(changed))
        XCTAssertEqual(model.carriedClientSize, changed)

        await model.stop()
    }

    /// Sizes reported while the screen settles reach tmux once, the last of them, after the quiet; a claim goes
    /// at once.
    func testChangedSizesReachTmuxOnceTheScreenSettles() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            initialClientSize: Self.initialClientSize,
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }

        let landscape = TmuxSessionController.ClientSize(cols: 106, rows: 17)
        XCTAssertTrue(model.submitClientSizeIfChanged(.init(cols: 70, rows: 25)))
        XCTAssertTrue(model.submitClientSizeIfChanged(.init(cols: 90, rows: 20)))
        XCTAssertTrue(model.submitClientSizeIfChanged(landscape))
        XCTAssertEqual(model.carriedClientSize, landscape)
        XCTAssertTrue(sent.isEmpty)

        clock.advance(by: 1)
        XCTAssertEqual(sent, [landscape])

        XCTAssertTrue(model.submitClientSizeIfChanged(landscape, claimActiveViewport: true))
        XCTAssertEqual(sent, [landscape, landscape])
        await model.stop()
    }

    /// A runtime that has not attached yet (a retry still connecting) is not disconnected: returning to the
    /// foreground reports nothing for it.
    func testForegroundBeforeTheFirstConnectionReportsNoDisconnect() async throws {
        var updates: [TerminalRuntimeStateUpdate] = []
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in ForegroundInactiveTransport(isActive: true) },
            onRuntimeStateChange: { updates.append($0) }
        )
        updates.removeAll()

        model.handleAppLifecyclePhase(.active)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(updates.filter { $0.source == .foreground }, [])
        await model.stop()
    }

    func testForegroundInvalidatesInactiveTransportAndReportsForegroundDisconnect() async throws {
        let target = makeTarget()
        let instanceID = UUID()
        let transport = ForegroundInactiveTransport(isActive: false)
        var updates: [TerminalRuntimeStateUpdate] = []
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: instanceID,
            transportFactory: { _ in transport },
            onRuntimeStateChange: { updates.append($0) },
            initialClientSize: Self.initialClientSize
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }

        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        model.session?.handleStateForTesting(.ready)
        updates.removeAll()

        model.handleAppLifecyclePhase(.active)

        try await waitUntil("inactive foreground transport was not invalidated") {
            await transport.closeDispositions().contains(.invalidated)
        }
        try await waitUntil("foreground disconnect was not reported") {
            updates.contains {
                $0.workspaceID == target.workspace.id
                    && $0.instanceID == instanceID
                    && $0.source == .foreground
                    && $0.state.disconnectedReason == GhosttyTerminalDisconnectReasonClassifier
                        .foregroundMissingHost()
            }
        }
        await model.stop()
    }

    func testForegroundDoesNotProbeTransportWhileSessionIsStillConnecting() async throws {
        let target = makeTarget()
        let transport = ForegroundInactiveTransport(isActive: false)
        var updates: [TerminalRuntimeStateUpdate] = []
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { updates.append($0) },
            initialClientSize: Self.initialClientSize
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }

        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await waitUntil("session did not enter a connecting state") {
            guard let state = model.session?.state else { return false }
            switch state {
            case .attaching, .syncing:
                return true
            case .detached, .ready, .closed:
                return false
            }
        }
        updates.removeAll()

        model.handleAppLifecyclePhase(.active)
        try await Task.sleep(for: .milliseconds(80))

        let activeCheckCount = await transport.activeCheckCount()
        let closeDispositions = await transport.closeDispositions()
        XCTAssertEqual(activeCheckCount, 0)
        XCTAssertTrue(closeDispositions.isEmpty)
        XCTAssertTrue(updates.allSatisfy { $0.source != .foreground })
        await model.stop()
    }

    func testStaleForegroundProbeDoesNotInvalidateStoppedLink() async throws {
        let runtime = try GhosttyKitRuntime()
        let transport = ForegroundSuspendingTransport(isActiveAfterResume: false)
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: transport,
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { _, _, _, _, completion in
                completion(.failure(.surfaceCreationFailed(
                    GHOSTTY_TERMINAL_SURFACE_RESULT_INVALID_INPUT
                )))
            }
        )
        defer {
            Task { @MainActor in
                await session.shutdown()
            }
        }

        session.connect(viewport: .default)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        session.handleStateForTesting(.ready)

        var invalidatedReasons: [TerminalDisconnectReason] = []
        let probe = Task { @MainActor in
            await session.invalidateInactiveTransportOnForeground { reason in
                invalidatedReasons.append(reason)
            }
        }
        try await waitUntil("transport was not probed") {
            await transport.activeCheckCount() == 1
        }

        await session.disconnect()
        await transport.resumeActiveCheck()
        let reason = await probe.value
        let closeDispositions = await transport.closeDispositions()

        XCTAssertNil(reason)
        XCTAssertTrue(invalidatedReasons.isEmpty)
        XCTAssertEqual(closeDispositions, [.reusable])
    }

    /// With the tall screen on, the attach asks tmux for the rows the screen shows, as the window may be split; once
    /// the topology says it shows one pane, 2.5 times those rows go to tmux, once.
    func testTheTallScreenAttachesAtTheRowsShownUntilTheTopologySaysOnePane() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)

        try await waitUntil("transport did not start after viewport report") {
            await transport.didStart()
        }
        let started = await transport.startedViewport()
        let viewport = try XCTUnwrap(started)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(policy.factor, 2.5)
        XCTAssertGreaterThan(policy.visibleRows, 0)
        XCTAssertEqual(UInt32(viewport.rows), policy.visibleRows, "the attach was tall before the topology came")

        try await settleSinglePane(model, clock)
        let tallRows = UInt32((2.5 * Double(policy.visibleRows)).rounded(.up))
        XCTAssertEqual(sent, [.init(cols: UInt32(viewport.columns), rows: tallRows)])
        XCTAssertEqual(model.carriedClientSize, .init(cols: UInt32(viewport.columns), rows: tallRows))
        await model.stop()
    }

    /// A reconnect whose old session's window had one pane keeps the tall size until the topology says, rather than
    /// going to the rows shown and back.
    func testAReconnectsCarriedTallSizeStaysUntilTheTopology() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let carried = TmuxSessionController.ClientSize(cols: 52, rows: 200)
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            initialClientSize: carried,
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        model.carriedWindowIsSplit = false
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertFalse(policy.isSplit, "the old session's single pane counted as a split")
        XCTAssertTrue(policy.isTall)
        clock.advance(by: 1)
        try await settleSinglePane(model, clock)
        XCTAssertEqual(sent, [policy.clientSize], "not one size: the tall rows")
        await model.stop()
    }

    /// The shown window's split, once the topology says it, is told for the next attach to start from.
    func testTheShownWindowsSplitIsToldForTheNextAttach() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var told: [Bool] = []
        model.onShownWindowSplit = { told.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await settleSinglePane(model, clock)
        XCTAssertEqual(told, [false])
        await model.stop()
    }

    /// A new factor sends tmux one new size, through the settling wait; the same factor again sends nothing.
    func testAFactorChangeResendsTheSizeOnce() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let target = makeTarget()
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        let visible = try XCTUnwrap(model.clientSizePolicy).visibleRows
        try await settleSinglePane(model, clock)
        sent = []

        var settings = target.terminalSettings
        settings.tallScreenFactor = 3
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)

        XCTAssertEqual(sent.map(\.rows), [visible * 3])
        await model.stop()
    }

    /// A new terminal width sends tmux the widened columns once, through the settling wait; the rows stay.
    func testAWidthChangeResendsTheColumnsOnce() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let target = makeTarget()
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await settleSinglePane(model, clock)
        let before = try XCTUnwrap(model.clientSizePolicy).clientSize
        let measuredColumns = UInt32(try XCTUnwrap(model.screenColumns))
        XCTAssertEqual(before.cols, measuredColumns)
        sent = []

        var settings = target.terminalSettings
        settings.terminalWidthPercent = 150
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)

        XCTAssertEqual(sent.map(\.cols), [measuredColumns * 150 / 100])
        XCTAssertEqual(sent.map(\.rows), [before.rows])
        XCTAssertEqual(model.screenColumns, Int(measuredColumns), "the screen's columns were widened")
        await model.stop()
    }

    /// At a wider terminal the attach already asks tmux for the widened columns, its pixel width scaled with them.
    func testTheFirstConnectGoesOutAtTheWidenedColumns() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        var settings = TerminalSettings.default
        settings.terminalWidthPercent = 150
        let model = TmuxScreenModel(
            target: makeTarget(terminalSettings: settings),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in }
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = false
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start after viewport report") {
            await transport.didStart()
        }
        let started = await transport.startedViewport()
        let viewport = try XCTUnwrap(started)
        let screenColumns = try XCTUnwrap(model.screenColumns)
        XCTAssertEqual(Int(viewport.columns), screenColumns * 150 / 100)
        XCTAssertEqual(Int(viewport.pixelWidth), 1260 * Int(viewport.columns) / screenColumns)
        XCTAssertEqual(viewport.pixelHeight, 2268, "the rows' pixel height changed")
        XCTAssertEqual(UInt32(viewport.rows), try XCTUnwrap(model.clientSizePolicy).visibleRows)
        await model.stop()
    }

    /// Turning "Tall terminal" off in Settings sends tmux the rows shown, once; turning it back on, the tall rows.
    func testTurningTheTallTerminalOffSendsTheRowsShownOnce() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let target = makeTarget()
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await settleSinglePane(model, clock)
        let tall = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertTrue(tall.isTall)
        sent = []

        var settings = target.terminalSettings
        settings.usesTallTerminal = false
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)
        XCTAssertEqual(sent, [.init(cols: tall.columns, rows: tall.visibleRows)])
        XCTAssertEqual(model.clientSizePolicy?.factor, 1)

        settings.usesTallTerminal = true
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)
        XCTAssertEqual(sent, [.init(cols: tall.columns, rows: tall.visibleRows), tall.clientSize])
        await model.stop()
    }

    /// With the tall screen off (`VOICEMUX_TALL_SCREEN=0`), the factor changes nothing.
    func testAFactorChangeSendsNothingWithTheTallScreenOff() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let target = makeTarget()
        let model = TmuxScreenModel(
            target: target,
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = false
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        let started = await transport.startedViewport()
        let viewport = try XCTUnwrap(started)
        XCTAssertEqual(UInt32(viewport.rows), try XCTUnwrap(model.clientSizePolicy).visibleRows)

        var settings = target.terminalSettings
        settings.tallScreenFactor = 3
        try model.applyTerminalSettings(settings)
        clock.advance(by: 1)

        XCTAssertEqual(sent, [])
        await model.stop()
    }

    /// With the tall screen on, a shown pane on its alternate screen sends tmux the rows above the toolbar, once,
    /// through the settling wait; leaving it sends the tall rows again.
    func testAFullScreenProgramGetsTheRowsAboveTheToolbar() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await settleSinglePane(model, clock)
        sent = []
        let tall = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertTrue(tall.isTall)
        let altRows = try XCTUnwrap(tall.altRows)
        XCTAssertLessThanOrEqual(altRows, tall.visibleRows, "a full-screen program got rows below the toolbar")

        let monitor = model.alternateScreenMonitor
        monitor.run = { _ in "%1 1\n" }
        try XCTUnwrap(model.session).onPaneScrollRouteChange?(1, .altScreenCursor)
        try await waitUntil("the pane never went to its alternate screen") {
            await MainActor.run { model.clientSizePolicy?.focusedPaneOnAlternateScreen == true }
        }
        clock.advance(by: 1)
        XCTAssertEqual(sent, [.init(cols: tall.columns, rows: altRows)])

        monitor.run = { _ in "%1 0\n" }
        monitor.noteRoute(.viewport, of: 1)
        try await waitUntil("tmux's answer never took the pane off its alternate screen") {
            await MainActor.run { model.clientSizePolicy?.focusedPaneOnAlternateScreen == false }
        }
        clock.advance(by: 1)
        XCTAssertEqual(sent, [.init(cols: tall.columns, rows: altRows), tall.clientSize])
        await model.stop()
    }

    /// The keyboard's cover reaches this session's model alone (each screen tells its own, 0 once behind): with the
    /// shell's screen shown nothing is sent, the one exception being a full-screen program, which gets the rows above
    /// the keyboard, and its rows above the toolbar again once it goes down.
    func testTheKeyboardsCoverResizesOnlyAFullScreenProgram() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await settleSinglePane(model, clock)
        sent = []
        let tall = try XCTUnwrap(model.clientSizePolicy)

        // The shell's screen: the keyboard never resizes it.
        model.terminalScreenAdapter.noteBottomCover(300)
        clock.advance(by: 1)
        XCTAssertEqual(sent, [], "the keyboard resized the shell's screen")

        let monitor = model.alternateScreenMonitor
        monitor.run = { _ in "%1 1\n" }
        try XCTUnwrap(model.session).onPaneScrollRouteChange?(1, .altScreenCursor)
        try await waitUntil("the pane never went to its alternate screen") {
            await MainActor.run { model.clientSizePolicy?.focusedPaneOnAlternateScreen == true }
        }
        clock.advance(by: 1)
        let aboveKeyboard = try XCTUnwrap(sent.last, "the program got no rows")
        XCTAssertLessThan(aboveKeyboard.rows, try XCTUnwrap(tall.altRows), "not the rows above the keyboard")

        model.terminalScreenAdapter.noteBottomCover(0)
        clock.advance(by: 1)
        XCTAssertEqual(sent.last, .init(cols: tall.columns, rows: try XCTUnwrap(tall.altRows)),
                       "the keyboard going down didn't give the program its rows above the toolbar again")
        await model.stop()
    }

    /// The top chrome changing under a full-screen program moves tmux's first row with no new viewport size: the
    /// rows above the toolbar are worked out again, and sent through the settling wait.
    func testATopChromeChangeUnderAFullScreenProgramResendsItsRows() async throws {
        let points = TerminalTopOverscan.points
        let screenBottom = TerminalTopOverscan.screenBottom
        defer {
            TerminalTopOverscan.points = points
            TerminalTopOverscan.screenBottom = screenBottom
        }
        TerminalTopOverscan.points = 0
        TerminalTopOverscan.screenBottom = 0
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 760), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        model.alternateScreenMonitor.run = { _ in "%1 1\n" }
        try XCTUnwrap(model.session).handleTopology(Self.topology)
        try await waitUntil("the pane never went to its alternate screen") {
            await MainActor.run { model.clientSizePolicy?.focusedPaneOnAlternateScreen == true }
        }
        clock.advance(by: 1)
        let before = try XCTUnwrap(model.clientSizePolicy?.altRows)
        // The attach already had these rows (the rows shown, before the topology came), so none went again.
        XCTAssertEqual(model.clientSizePolicy?.rows, before)
        XCTAssertEqual(sent, [])

        // The grid moves down by up to a row as the chrome's bottom edge moves a pixel at a time. The viewport is a
        // hair over whole rows, so a shift of more than the toolbar's padding costs the program its last row.
        var after: UInt32?
        for pixel in 1...150 {
            TerminalTopOverscan.screenBottom = CGFloat(pixel) / 3
            if let rows = model.clientSizePolicy?.altRows, rows != before {
                after = rows
                break
            }
        }
        let changed = try XCTUnwrap(after, "the alternate screen's rows never followed the top chrome")
        clock.advance(by: 1)
        XCTAssertEqual(sent.last?.rows, changed)
        await model.stop()
    }

    /// A window that shows two panes side by side gets the rows shown, sent once; zooming on a pane sends the tall
    /// rows once, and unzooming the rows shown again.
    func testASplitWindowGetsTheRowsShownAndAZoomedOneTheTallRows() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        model.alternateScreenMonitor.run = { _ in "%1 0\n%2 0\n" }
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        let attached = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertFalse(attached.isTall, "the attach was tall before the topology came")
        let shown = TmuxSessionController.ClientSize(cols: attached.columns, rows: attached.visibleRows)
        let tall = TmuxClientSizePolicy(visibleRows: attached.visibleRows, columns: attached.columns, factor: 2.5)
        let session = try XCTUnwrap(model.session)

        // Split at the attach: it already has the rows shown, so nothing more goes.
        let steps: [(zoomed: Bool, sent: [TmuxSessionController.ClientSize])] = [
            (false, []),
            (true, [tall.clientSize]),
            (false, [tall.clientSize, shown]),
        ]
        for (zoomed, expected) in steps {
            session.handleTopology(Self.split(zoomed: zoomed))
            try await waitUntil("the split never reached the size policy") {
                await MainActor.run { model.clientSizePolicy?.isSplit == !zoomed }
            }
            clock.advance(by: 1)
            session.handleTopology(Self.split(zoomed: zoomed))
            try await Task.sleep(for: .milliseconds(50))
            clock.advance(by: 1)
            XCTAssertEqual(sent, expected, "zoomed: \(zoomed)")
        }
        await model.stop()
    }

    /// With the tall screen off (`VOICEMUX_TALL_SCREEN=0`), a pane on its alternate screen keeps today's size while
    /// the keyboard is down. tmux is still asked, so the pane is shown from its top with no slide (2ef7167d).
    func testTheAlternateScreenKeepsTodaysSizeWithTheTallScreenOff() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = false
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        let today = try XCTUnwrap(model.clientSizePolicy)

        // The topology and the pane's route reach the model as they do from tmux and the surface: tmux is asked,
        // and its answer marks the pane, whose size stays today's.
        var asked: [String] = []
        let monitor = model.alternateScreenMonitor
        monitor.run = { asked.append($0); return "%1 1\n" }
        let session = try XCTUnwrap(model.session)
        session.handleTopology(Self.topology)
        session.onPaneScrollRouteChange?(1, .altScreenCursor)
        try await Task.sleep(for: .milliseconds(150))
        clock.advance(by: 1)

        XCTAssertFalse(asked.isEmpty, "tmux wasn't asked whether the pane is on its alternate screen")
        XCTAssertTrue(monitor.isShownPaneOnAlternateScreen)
        XCTAssertEqual(sent, [], "the alternate screen resized tmux at today's size with the keyboard down")
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(policy.rows, policy.visibleRows)
        XCTAssertEqual(policy.clientSize, today.clientSize)
        XCTAssertTrue(policy.focusedPaneOnAlternateScreen)
        XCTAssertFalse(policy.usesAltRows, "a full-screen program at today's size took its rows with the keyboard down")
        await model.stop()
    }

    private static let topology = TmuxSessionController.TopologySnapshot(
        sessionName: "base",
        windows: [.init(id: 1, name: "w", active: true, zoomed: false, width: 47, height: 38, activePaneID: 1)],
        panes: [.init(
            id: 1, windowID: 1, x: 0, y: 0, width: 47, height: 38, columns: 47, rows: 38,
            currentCommand: "", currentPath: "", phase: .live
        )],
        activeWindowID: 1
    )

    /// A reconnect whose old window was split goes by that, not by the carried rows: here they are a row more than
    /// the new rows shown (a rotation, a bigger font), which a comparison of rows would read as a tall size.
    func testAReconnectFromASplitWindowStaysAtTheRowsShown() async throws {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            initialClientSize: .init(cols: 52, rows: 43),
            clientSizeScheduler: clock.scheduler
        )
        defer {
            Task { @MainActor in
                await model.stop()
            }
        }
        model.tallScreenEnabled = true
        model.carriedWindowIsSplit = true
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(policy.visibleRows, 42, "the carried rows aren't the rows shown plus one")
        XCTAssertTrue(policy.isSplit)
        XCTAssertFalse(policy.isTall)
        clock.advance(by: 1)
        XCTAssertEqual(sent, [.init(cols: policy.columns, rows: policy.visibleRows)], "a tall size went to a split window")
        await model.stop()
    }

    /// Gives the model the one-pane topology and lets the size it asks for go to tmux.
    private func settleSinglePane(_ model: TmuxScreenModel, _ clock: ManualClientSizeClock) async throws {
        try XCTUnwrap(model.session).handleTopology(Self.topology)
        try await waitUntil("the topology never reached the size policy") {
            await MainActor.run { model.clientSizePolicy?.isSplit == false }
        }
        clock.advance(by: 1)
    }

    /// One window of two panes side by side, zoomed on the first or not.
    private static func split(zoomed: Bool) -> TmuxSessionController.TopologySnapshot {
        TmuxSessionController.TopologySnapshot(
            sessionName: "base",
            windows: [.init(id: 1, name: "w", active: true, zoomed: zoomed, width: 47, height: 38, activePaneID: 1)],
            panes: [1, 2].map {
                .init(id: $0, windowID: 1, x: $0 == 1 ? 0 : 24, y: 0, width: zoomed ? 47 : 23, height: 38,
                      columns: zoomed ? 47 : 23, rows: 38, currentCommand: "", currentPath: "", phase: .live)
            },
            activeWindowID: 1
        )
    }

    private func waitUntil(
        _ failureMessage: String,
        timeout: Duration = .seconds(2),
        condition: () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail(failureMessage)
    }

    private func makeTarget(terminalSettings: TerminalSettings = .default) -> SessionTarget {
        let server = SavedServer(
            displayName: "Build Host",
            host: "build.example.test",
            username: "builder"
        )
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "base")
        return SessionTarget(
            server: server,
            workspace: workspace,
            sshAuth: .password(
                username: server.username,
                password: "secret",
                identityID: server.identityID,
                displayLabel: server.displayName
            ),
            terminalSettings: terminalSettings
        )
    }

    private static let initialClientSize = TmuxSessionController.ClientSize(
        cols: 47,
        rows: 38
    )
}

private actor ForegroundInactiveTransport: TmuxControlTransport, TmuxControlTransportLivenessChecking {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let isActive: Bool
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var started = false
    private var recordedInitialViewport: TmuxControlViewport?
    private var recordedActiveCheckCount = 0
    private var recordedCloseDispositions: [TmuxControlTransportCloseDisposition] = []

    init(isActive: Bool) {
        self.isActive = isActive

        var capturedContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        recordedInitialViewport = initialViewport
        started = true
    }

    func send(_ data: Data) async throws {
        if TmuxControlClientExit.isRequested(in: data) {
            continuation.finish()
        }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        recordedCloseDispositions.append(disposition)
        continuation.finish()
    }

    func isControlChannelActive() async -> Bool {
        recordedActiveCheckCount += 1
        return isActive
    }

    func didStart() -> Bool {
        started
    }

    func startedViewport() -> TmuxControlViewport? {
        recordedInitialViewport
    }

    func closeDispositions() -> [TmuxControlTransportCloseDisposition] {
        recordedCloseDispositions
    }

    func activeCheckCount() -> Int {
        recordedActiveCheckCount
    }
}

private actor ForegroundSuspendingTransport: TmuxControlTransport, TmuxControlTransportLivenessChecking {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>

    private let isActiveAfterResume: Bool
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private var activeCheckContinuation: CheckedContinuation<Void, Never>?
    private var started = false
    private var recordedActiveCheckCount = 0
    private var recordedCloseDispositions: [TmuxControlTransportCloseDisposition] = []

    init(isActiveAfterResume: Bool) {
        self.isActiveAfterResume = isActiveAfterResume

        var capturedContinuation: AsyncThrowingStream<Data, Error>.Continuation?
        receivedBytes = AsyncThrowingStream { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        _ = initialViewport
        started = true
    }

    func send(_ data: Data) async throws {
        if TmuxControlClientExit.isRequested(in: data) {
            continuation.finish()
        }
    }

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        recordedCloseDispositions.append(disposition)
        continuation.finish()
    }

    func isControlChannelActive() async -> Bool {
        recordedActiveCheckCount += 1
        await withCheckedContinuation { continuation in
            activeCheckContinuation = continuation
        }
        return isActiveAfterResume
    }

    func resumeActiveCheck() {
        activeCheckContinuation?.resume()
        activeCheckContinuation = nil
    }

    func didStart() -> Bool {
        started
    }

    func closeDispositions() -> [TmuxControlTransportCloseDisposition] {
        recordedCloseDispositions
    }

    func activeCheckCount() -> Int {
        recordedActiveCheckCount
    }
}
