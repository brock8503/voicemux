import Foundation
import UIKit
import XCTest

@testable import VoiceMux

/// The picker's preview of a window, captured from the session's live pane: one pane gives one image at the
/// window's origin and no lines between panes; a pane the session doesn't have gives none. Pins them ahead of
/// breaking up the capture.
@MainActor
final class TmuxPickerPreviewTests: XCTestCase {
    func testAOnePaneWindowsPreviewIsItsPane() async throws {
        let runtime = try GhosttyKitRuntime()
        let session = TmuxTerminalSession(
            app: runtime.appHandleForTesting,
            transport: DeterministicTmuxControlTransport(chunks: []),
            baseSurfaceConfig: { runtime.makeTmuxBaseSurfaceConfig() },
            paneViewTheme: { .voicemuxDark }
        )
        session.updateViewportMeasurement(try XCTUnwrap(runtime.measureTmuxViewportLayout(
            size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale
        )))
        try await hydratePane(in: session)
        let surface = try XCTUnwrap(session.surfacesByPaneID[0])
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(surface.renderer.view)
        window.isHidden = false
        try await waitUntil { surface.renderer.presentation == .ready }

        let budget = GhosttyPanePreviewSession.PixelBudget(width: 600, height: 600)
        let preview = await session.capturePickerPreview(paneID: 0, budget: budget)
        let captured = try XCTUnwrap(preview, "the live pane gave no preview")
        XCTAssertEqual(captured.panes.count, 1)
        XCTAssertEqual(captured.panes.first?.origin, .zero)
        XCTAssertTrue(captured.separators.isEmpty)
        XCTAssertGreaterThan(captured.size.width, 0)
        XCTAssertGreaterThan(captured.size.height, 0)

        let none = await session.capturePickerPreview(paneID: 5, budget: budget)
        XCTAssertNil(none, "a pane the session doesn't have")

        window.isHidden = true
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
        try await waitUntil { session.surfacesByPaneID[0] != nil }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out waiting for the native pane")
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}
