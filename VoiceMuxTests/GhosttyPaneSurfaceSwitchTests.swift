import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// A viewport that moves from one pane to another, as a slide or a follow does, shows only the pane it moved to. The
/// pane it left is no longer drawn there: surfaces draw on a clear background, so a view left behind shows over the
/// next pane wherever that pane's cells are blank.
@MainActor
final class GhosttyPaneSurfaceSwitchTests: XCTestCase {
    /// Pane 7, then pane 8, then pane 7 again: pane 8 isn't left in the viewport over pane 7.
    func testAViewportBackOnItsFirstPaneShowsOnlyThatPane() async throws {
        let first = try await managedSurface()
        let second = try await managedSurface()
        let viewport = container()

        show(first, in: viewport)
        show(second, in: viewport)
        show(first, in: viewport)

        XCTAssertFalse(
            second.view.isDescendant(of: viewport), "the pane the viewport left stayed over the one it shows"
        )
        XCTAssertTrue(first.view.isDescendant(of: viewport))
        XCTAssertFalse(first.view.isHidden)
    }

    /// A viewport moving on hides the pane it left, so nothing of it is drawn there while the next pane shows.
    func testAViewportMovingToAnotherPaneTakesTheFirstAway() async throws {
        let first = try await managedSurface()
        let second = try await managedSurface()
        let viewport = container()

        show(first, in: viewport)
        show(second, in: viewport)

        XCTAssertFalse(first.view.isDescendant(of: viewport), "the pane the viewport left is still in it")
        XCTAssertTrue(second.view.isDescendant(of: viewport))
        XCTAssertFalse(second.view.isHidden)
    }

    /// A pane the kept terminal holds stays there when the screen's viewport moves on from it.
    func testMovingOnLeavesAPaneTheKeptTerminalHolds() async throws {
        let first = try await managedSurface()
        let second = try await managedSurface()
        let screen = container()
        let kept = container(claims: true)

        show(first, in: screen)
        show(first, in: kept)
        show(second, in: screen)

        XCTAssertTrue(first.view.isDescendant(of: kept), "moving the screen on took the kept terminal's pane")
        XCTAssertFalse(first.view.isHidden, "moving the screen on hid the kept terminal's pane")
    }

    private func container(claims: Bool = false) -> GhosttyPaneScrollContainerView {
        let container = GhosttyPaneScrollContainerView(claiming: claims)
        container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        return container
    }

    private func show(_ surface: GhosttyManagedSurface, in container: GhosttyPaneScrollContainerView) {
        container.update(
            surface: surface, displayScale: 2,
            submitRouteForwardedMouseScroll: nil, submitRouteForwardedMousePosition: nil
        )
    }

    /// Pane %0's surface, from its own session hydrated with one pane.
    private func managedSurface() async throws -> GhosttyManagedSurface {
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
        return pane.screenSurface(id: UUID())
    }

    private func drain(_ controller: TmuxSessionController) async {
        await withCheckedContinuation { continuation in
            controller.queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
}
