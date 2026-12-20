import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// A key sent to a pane (a toolbar key, a hardware key) is the user's input, as typed text is: the surface tells
/// its viewport (`onInputSent`), which follows the cursor sideways for a while (`GhosttyTerminalHorizontalPan`).
/// Replaces the retired UI test WideTerminalUITests.testAToolbarKeyShowsTheCursor.
@MainActor
final class GhosttyManagedSurfaceKeyInputTests: XCTestCase {
    func testAKeySentToThePaneCountsAsTheUsersInput() async throws {
        let surface = try await paneZeroSurface()
        var told = 0
        surface.onInputSent = { told += 1 }

        XCTAssertEqual(surface.sendKeyEvent(GhosttySurfaceKeyEvent(keyCode: .arrowLeft)), .accepted)
        XCTAssertEqual(told, 1, "a key sent to the pane didn't count as the user's input")
        XCTAssertEqual(surface.sendInput("x"), .accepted)
        XCTAssertEqual(told, 2, "typed text didn't count as the user's input")
    }

    /// Pane %0's surface, from its own session hydrated with one pane and drawn in a window (as
    /// `TmuxPaneHomeEndKeyTests.paneZero`, which is private there).
    private func paneZeroSurface() async throws -> GhosttyManagedSurface {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark },
            createPaneSurface: { setup, controller, terminal, failure, completion in
                TmuxPaneSurface.create(
                    setup: setup, controller: controller, terminal: terminal, onRendererFailure: failure,
                    wrapFence: { $0 }, completion: completion
                )
            }
        )
        addTeardownBlock { await session.shutdown() }
        let measurement = try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        ))
        session.updateViewportMeasurement(measurement)
        let recorder = ControllerOutboundRecorder()
        session.controller.setOutboundSink { recorder.append($0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.controller.start(initialSize: .init(cols: 83, rows: 44)) { continuation.resume(with: $0) }
        }
        session.controller.pump(Data("%begin 1 1 0\n%end 1 1 0\n%session-changed $42 main\n".utf8))
        await drain(session.controller)
        session.controller.pump(Data((
            "%begin 2 2 1\n3.1\n%end 2 2 1\n%begin 3 3 1\n%end 3 3 1\n"
            + "%begin 4 4 1\n$42 @0 1 %0 83 44 b7dd,83x44,0,0,0 b7dd,83x44,0,0,0 test\n%end 4 4 1\n"
        ).utf8))
        await drain(session.controller)
        session.controller.pump(Data((5...9).map { "%begin \($0) \($0) 1\n%end \($0) \($0) 1\n" }.joined().utf8))
        for _ in 0..<3 { await drain(session.controller) }
        for _ in 0..<150 where session.surfacesByPaneID[0] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pane = try XCTUnwrap(session.surfacesByPaneID[0])
        let surface = pane.screenSurface(id: UUID())
        // A renderer takes keys once it is drawn in a window.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(pane.renderer.view)
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }
        for _ in 0..<100 where pane.renderer.presentation != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(pane.renderer.presentation, .ready)
        await drain(session.controller)
        return surface
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
