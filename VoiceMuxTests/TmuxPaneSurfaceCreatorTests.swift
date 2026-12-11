import Foundation
import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// What the session hands the creator of a pane's surface: its app, the pane's terminal, the pane's metrics and
/// the theme, and a renderer failure that reaches the session. Pins them ahead of the creator taking the
/// renderer's setup whole.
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
            createPaneSurface: { setup, _, terminal, failure, completion in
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

    private func hydratePane(in session: TmuxTerminalSession) async throws {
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
}
