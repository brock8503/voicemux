import Foundation
import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// What the session hands the creator of a pane's surface (its app, the pane's terminal, the pane's metrics and
/// the theme, and a renderer failure that reaches the session), and what it does with what the creator gives back.
@MainActor
final class TmuxPaneSurfaceCreatorTests: XCTestCase {
    func testTheSessionHandsTheCreatorWhatThePaneDrawsWith() async throws {
        let runtime = try GhosttyKitRuntime()
        let received = Received()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .dracula },
            createPaneSurface: { setup, controller, terminal, failure, completion in
                received.create = {
                    TmuxPaneSurface.create(
                        setup: setup, controller: controller, terminal: terminal, onRendererFailure: failure,
                        completion: completion
                    )
                }
                received.app = setup.app
                received.paneID = terminal.paneID
                received.metrics = setup.metrics
                received.theme = setup.theme
                received.failure = failure
                received.completion = completion
            }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await hydratePane(in: session)
        try await waitUntil { received.failure != nil }

        XCTAssertEqual(received.app, runtime.appHandleForTesting)
        XCTAssertEqual(received.paneID, 0)
        XCTAssertEqual(received.metrics, measurement.displayMetrics(columns: 83, rows: 44))
        XCTAssertEqual(received.theme, .dracula)
        XCTAssertEqual(session.presentation(for: 0), .pending)
        received.failure?(0)
        var failed = false
        if case .failed = session.presentation(for: 0) { failed = true }
        XCTAssertTrue(failed, "the renderer's failure didn't reach the session: \(session.presentation(for: 0))")
        // The creation ends, so the session's shutdown doesn't wait on it.
        received.completion?(.failure(.registrationFailed(CancellationError())))
        await session.shutdown()
        withExtendedLifetime(runtime) {}
    }

    /// Under a `pane-border-status` line tmux's pane is a row shorter than its layout cell, which the screen lays the
    /// pane out in: the surface is the cell's size, the extra row drawn below the grid, so the frame it draws (as
    /// tall as its view) is the size its first frame is waited for at. One a row short never came.
    func testAPaneARowShorterThanItsCellIsSizedToTheCell() async throws {
        let runtime = try GhosttyKitRuntime()
        let received = Received()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .dracula },
            createPaneSurface: { setup, _, _, failure, completion in
                received.metrics = setup.metrics
                received.failure = failure
                received.completion = completion
            }
        )
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        try await hydratePane(in: session, paneRows: 43)
        try await waitUntil { received.metrics != nil }

        let pane = try XCTUnwrap(session.controller.topology?.panes.first)
        XCTAssertEqual([pane.height, pane.rows], [44, 43], "tmux's pane isn't a row shorter than its cell")
        XCTAssertEqual(received.metrics, measurement.displayMetrics(columns: 83, rows: 44))
        received.completion?(.failure(.registrationFailed(CancellationError())))
        await session.shutdown()
        withExtendedLifetime(runtime) {}
    }

    /// A creation that fails fails the pane's presentation; nothing is left creating or created.
    func testAFailedCreationFailsThePane() async throws {
        let pending = try await sessionAwaitingCreation()
        let (runtime, session, received) = (pending.runtime, pending.session, pending.received)
        received.completion?(.failure(.registrationFailed(CancellationError())))
        XCTAssertEqual(session.presentation(for: 0), .failed(TerminalDisconnectReason(
            kind: .runtime, message: "Terminal renderer could not be created. Reconnect to try again."
        )))
        XCTAssertEqual(session.creatingPaneIDsForTesting, [])
        XCTAssertNil(session.surfacesByPaneID[0])
        await session.shutdown()
        withExtendedLifetime(runtime) {}
    }

    /// A renderer failure reported while the surface was being created fails the surface it gives.
    func testAFailureWhileCreatingFailsTheSurfaceItGives() async throws {
        let pending = try await sessionAwaitingCreation()
        let (runtime, session, received) = (pending.runtime, pending.session, pending.received)
        received.failure?(0)
        received.create?()
        try await waitUntil { session.surfacesByPaneID[0] != nil }
        let surface = try XCTUnwrap(session.surfacesByPaneID[0])
        XCTAssertEqual(surface.renderer.presentation, .failed(TerminalDisconnectReason(
            kind: .runtime, message: "Terminal pane could not be initialized. Reconnect to try again."
        )))
        XCTAssertEqual(session.creatingPaneIDsForTesting, [])
        await session.shutdown()
        withExtendedLifetime(runtime) {}
    }

    /// A surface that arrives once the session is shutting down is closed, and the shutdown then finishes.
    func testASurfaceArrivingDuringShutdownIsClosed() async throws {
        let pending = try await sessionAwaitingCreation()
        let (runtime, session, received) = (pending.runtime, pending.session, pending.received)
        let shutDown = Task { await session.shutdown() }
        try await Task.sleep(for: .milliseconds(50))
        received.create?()
        await shutDown.value
        XCTAssertNil(session.surfacesByPaneID[0])
        XCTAssertEqual(session.creatingPaneIDsForTesting, [])
        withExtendedLifetime(runtime) {}
    }

    /// A session whose one pane's surface is being created, held until the test ends the creation.
    private struct PendingCreation {
        let runtime: GhosttyKitRuntime
        let session: TmuxTerminalSession
        let received: Received
    }

    private func sessionAwaitingCreation() async throws -> PendingCreation {
        let runtime = try GhosttyKitRuntime()
        let received = Received()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { setup, controller, terminal, failure, completion in
                received.failure = failure
                received.completion = completion
                received.create = {
                    TmuxPaneSurface.create(
                        setup: setup, controller: controller, terminal: terminal, onRendererFailure: failure,
                        completion: completion
                    )
                }
            }
        )
        session.updateViewportMeasurement(try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        )))
        try await hydratePane(in: session)
        try await waitUntil { received.create != nil }
        return PendingCreation(runtime: runtime, session: session, received: received)
    }

    /// Attaches a window of one pane in an 83x44 layout cell, which tmux gives `paneRows` rows when given (its state
    /// line, `list-panes`, says so; the cell's rows without one).
    private func hydratePane(in session: TmuxTerminalSession, paneRows: Int? = nil) async throws {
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
        // The kit's list-panes fields: id, size, cursor, then modes, with the cursor's row and the command last.
        let state = paneRows.map { "%0;83;\($0);0;0;1;block;;0;0;0;0;0;1;0;0;0;0;0;0;0;0;0;0;\($0 - 1);;zsh;/tmp\n" }
        let hydration = (5...9).map {
            "%begin \($0) \($0) 1\n\($0 == 5 ? state ?? "" : "")%end \($0) \($0) 1\n"
        }.joined()
        session.controller.pump(Data(hydration.utf8))
        for _ in 0..<3 { await drain(session.controller) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for the creator")
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}

/// What the creator was handed.
@MainActor
private final class Received {
    var app: ghostty_app_t?
    var paneID: TmuxPaneID?
    var metrics: GhosttySurfaceDisplayMetrics?
    var theme: TerminalTheme?
    var failure: (@MainActor (TmuxPaneID) -> Void)?
    var completion: (@MainActor (Result<TmuxPaneSurface, TerminalPaneRenderer.CreateError>) -> Void)?
    /// Creates the pane's surface for real with what the creator was handed.
    var create: (() -> Void)?
}
