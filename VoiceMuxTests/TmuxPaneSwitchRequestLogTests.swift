import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// A pane switch logs when it was asked for, so a phone log times the tap to tmux's reply (`pane.switched`) and to the
/// end of the switch's hold (`redraw.settled`), not only the reply onward.
@MainActor
final class TmuxPaneSwitchRequestLogTests: XCTestCase {
    func testAFocusOnAnotherPaneLogsTheRequestWithThePane() async throws {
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
        let store = VoiceMuxLogger.shared.store
        store.clear()

        let secondSurfaceID = try XCTUnwrap(adapter.terminalScreenPresentationProjection.viewport.panes
            .first(where: { adapter.tmuxPaneID(for: $0.id) == 1 })?.id)
        _ = adapter.focusPane(secondSurfaceID)
        await drain(session.controller)

        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains(" info terminal pane.switchRequested pane=1"), log)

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
