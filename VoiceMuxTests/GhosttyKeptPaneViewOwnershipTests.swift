import GhosttyKit
import UIKit
import XCTest

@testable import VoiceMux

/// A reconnect hands the old terminal's pane views from the screen's viewport to the kept terminal over it. The
/// screen's viewport can update again as it leaves, after that hand-over; the kept terminal keeps the views.
@MainActor
final class GhosttyKeptPaneViewOwnershipTests: XCTestCase {
    /// The screen's viewport updates after the kept terminal took the pane: the pane stays in the kept terminal.
    func testTheScreensViewportLeavesAPaneTheKeptTerminalHolds() async throws {
        let surface = try await managedSurface()
        let screen = container()
        let kept = container(claims: true)

        show(surface, in: screen)
        show(surface, in: kept)
        show(surface, in: screen)

        XCTAssertTrue(surface.view.isDescendant(of: kept), "the screen's viewport took the kept terminal's pane back")
        XCTAssertFalse(surface.view.isHidden)
    }

    /// The screen's viewport retires its container after the kept terminal took the pane: the pane stays shown there.
    func testRetiringTheScreensContainerLeavesTheKeptTerminalsPane() async throws {
        let surface = try await managedSurface()
        let screen = container()
        let kept = container(claims: true)

        show(surface, in: screen)
        show(surface, in: kept)
        screen.detachCurrentSurfaceForRemoval()

        XCTAssertTrue(surface.view.isDescendant(of: kept), "retiring the screen's container removed the kept pane")
        XCTAssertFalse(surface.view.isHidden, "retiring the screen's container hid the kept pane")
    }

    /// Once the kept terminal lets the pane go, a viewport shows it again.
    func testAPaneTheKeptTerminalLetGoShowsInAViewportAgain() async throws {
        let surface = try await managedSurface()
        let screen = container()
        let kept = container(claims: true)

        show(surface, in: kept)
        kept.detachCurrentSurfaceForRemoval()
        show(surface, in: screen)

        XCTAssertTrue(surface.view.isDescendant(of: screen))
        XCTAssertFalse(surface.view.isHidden)
    }

    /// The kept terminal's container leaves the window while it is still alive: a new viewport shows the pane.
    func testAPaneShowsInANewViewportOnceTheKeptTerminalLeavesTheWindow() async throws {
        let surface = try await managedSurface()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let kept = container(claims: true)
        window.addSubview(kept)
        show(surface, in: kept)

        kept.removeFromSuperview()
        let overview = container()
        show(surface, in: overview)

        XCTAssertTrue(surface.view.isDescendant(of: overview), "a kept terminal off screen still held the pane")
        XCTAssertFalse(surface.view.isHidden)
        withExtendedLifetime(kept) {}
    }

    /// The screen's viewport updated while the kept terminal still held the pane; once the kept terminal leaves, the
    /// viewport shows the pane by itself, with no update of its own to come.
    func testAViewportRefusedThePaneShowsItOnceTheKeptTerminalLeaves() async throws {
        let surface = try await managedSurface()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let kept = container(claims: true)
        let screen = container()
        window.addSubview(kept)
        window.addSubview(screen)
        show(surface, in: kept)
        show(surface, in: screen)
        XCTAssertTrue(surface.view.isDescendant(of: kept))

        kept.removeFromSuperview()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(surface.view.isDescendant(of: screen), "the viewport refused the pane never showed it")
        XCTAssertFalse(surface.view.isHidden)
    }

    /// Two viewports refused the pane, both still on screen when the kept terminal leaves: the one refused last,
    /// the screen that asked for the pane most recently, shows it, whichever order a table would list them in.
    func testTheViewportRefusedLastTakesThePaneWhenTheClaimEnds() async throws {
        let surface = try await managedSurface()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let kept = container(claims: true)
        let first = container()
        let last = container()
        [kept, first, last].forEach(window.addSubview)
        show(surface, in: kept)
        show(surface, in: last)
        show(surface, in: first)
        show(surface, in: last)

        kept.removeFromSuperview()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(surface.view.isDescendant(of: last), "the pane went to a viewport refused before the last")
    }

    /// The kept terminal let go by detaching the pane (released after Trust New Key or a retry) hands it to the
    /// viewport it refused, as leaving the window does.
    func testARefusedViewportShowsThePaneOnceTheKeptTerminalDetachesIt() async throws {
        let surface = try await managedSurface()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let kept = container(claims: true)
        let screen = container()
        [kept, screen].forEach(window.addSubview)
        show(surface, in: kept)
        show(surface, in: screen)

        kept.detachSurfaceIfNeeded(surface)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(surface.view.isDescendant(of: screen), "the viewport refused the pane never showed it")
    }

    /// A viewport refused one pane that goes on to show another keeps showing that one when the first pane's claim
    /// ends: the retry left for the first pane is stale.
    func testAViewportThatMovedOnToAnotherPaneIgnoresTheRetryForTheFirst() async throws {
        let first = try await managedSurface()
        let second = try await managedSurface()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let kept = container(claims: true)
        let screen = container()
        [kept, screen].forEach(window.addSubview)
        show(first, in: kept)
        show(first, in: screen)
        show(second, in: screen)
        XCTAssertTrue(second.view.isDescendant(of: screen))

        kept.removeFromSuperview()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(second.view.isDescendant(of: screen), "a stale retry took the viewport off the pane it shows")
        XCTAssertFalse(first.view.isDescendant(of: screen), "a stale retry put the earlier pane in the viewport")
    }

    /// A viewport refused the pane and then let go is freed, nothing runs for it when the claim ends, and what its
    /// retry carried goes then.
    func testARefusedViewportThatGoesAwayIsFreedAndNeverRetried() async throws {
        let surface = try await managedSurface()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let kept = container(claims: true)
        window.addSubview(kept)
        show(surface, in: kept)
        final class Token {}
        weak var goneScreen: GhosttyPaneScrollContainerView?
        weak var goneToken: Token?
        autoreleasepool {
            let screen = container()
            let token = Token()
            goneScreen = screen
            goneToken = token
            window.addSubview(screen)
            _ = screen.update(
                surface: surface, displayScale: 2,
                submitRouteForwardedMouseScroll: { _, _ in withExtendedLifetime(token) { .noFocusedSurface } },
                submitRouteForwardedMousePosition: nil
            )
            screen.removeFromSuperview()
        }
        XCTAssertNil(goneScreen, "the refused viewport's retry kept it alive")

        kept.removeFromSuperview()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertNil(surface.view.window, "a retry ran for a viewport that is gone")
        XCTAssertNil(goneToken, "the retry kept its update's arguments once the claim ended")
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

    /// Pane %0's surface, from a session hydrated with one pane.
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
