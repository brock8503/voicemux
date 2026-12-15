import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// Home and End reach a tmux pane by name, `send-keys -t %0 End`, so tmux encodes them for the pane's terminal:
/// tmux-256color panes expect `ESC [ 1 ~` and `ESC [ 4 ~`, not the kit's `ESC O H` and `ESC O F`, which turned on
/// less's follow mode and typed H or F in vim. They go in the order they were typed with the keys around them.
@MainActor
final class TmuxPaneHomeEndKeyTests: XCTestCase {
    private static let letterA = GhosttySurfaceKeyEvent(
        keyCode: .init(rawValue: 0x00), text: "a", unshiftedCodepoint: 0x61
    )
    private static let letterB = GhosttySurfaceKeyEvent(
        keyCode: .init(rawValue: 0x0B), text: "b", unshiftedCodepoint: 0x62
    )

    func testEndTypedBetweenLettersGoesByNameInTypingOrder() async throws {
        let pane = try await paneZero()
        let (surface, controller, recorder) = (pane.surface, pane.controller, pane.recorder)

        XCTAssertEqual(surface.sendKeyEvent(Self.letterA), .accepted)
        XCTAssertEqual(surface.sendKeyEvent(GhosttySurfaceKeyEvent(keyCode: .end)), .accepted)
        XCTAssertEqual(surface.sendKeyEvent(Self.letterB), .accepted)
        await drain(controller)

        XCTAssertEqual(
            sentKeys(recorder),
            ["send-keys -H -t %0 61", "send-keys -t %0 End", "send-keys -H -t %0 62"]
        )
    }

    func testHomeWithShiftGoesByItsModifiedName() async throws {
        let pane = try await paneZero()
        let (surface, controller, recorder) = (pane.surface, pane.controller, pane.recorder)

        XCTAssertEqual(surface.sendKeyEvent(GhosttySurfaceKeyEvent(keyCode: .home, mods: .shift)), .accepted)
        await drain(controller)

        XCTAssertEqual(sentKeys(recorder), ["send-keys -t %0 S-Home"])
    }

    /// The agent's keys, which wait for tmux to answer, go by name too.
    func testAnAwaitedHomeGoesByName() async throws {
        let pane = try await paneZero()
        let (surface, controller, recorder) = (pane.surface, pane.controller, pane.recorder)

        let sent = Task { await surface.sendKeyEventAwaitingCommandCompletion(GhosttySurfaceKeyEvent(keyCode: .home)) }
        for _ in 0..<50 where sentKeys(recorder, keep: true).isEmpty {
            await drain(controller)
        }
        XCTAssertEqual(sentKeys(recorder), ["send-keys -t %0 Home"])
        sent.cancel()
    }

    /// Every send-keys line written, in order. `keep` leaves them to be read again.
    private func sentKeys(_ recorder: ControllerOutboundRecorder, keep: Bool = false) -> [String] {
        let strings = recorder.takeStrings()
        if keep { strings.forEach { recorder.append(Data($0.utf8)) } }
        return strings.joined()
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.hasPrefix("send-keys") }
    }

    /// Pane %0's surface, from its own session hydrated with one pane, and what its controller writes from then on.
    private struct PaneZero {
        let surface: GhosttyManagedSurface
        let controller: TmuxSessionController
        let recorder: ControllerOutboundRecorder
    }

    private func paneZero() async throws -> PaneZero {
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
        _ = recorder.takeStrings()
        return PaneZero(surface: surface, controller: session.controller, recorder: recorder)
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
