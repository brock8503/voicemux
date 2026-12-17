import XCTest

@testable import VoiceMux

/// A turn with the keyboard up over a full-screen program: tmux hears its new rows once, after the keyboard settles
/// at the new width, not the rows under the other orientation's keyboard (1 in landscape), then those with no
/// keyboard, then the right ones.
@MainActor
extension TmuxScreenModelForegroundActiveCheckTests {
    func testATurnWithTheKeyboardUpSendsAFullScreenProgramsRowsOnce() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        let screen = model.terminalScreenAdapter

        // Landscape, under the portrait keyboard's cover; then the chrome moves it, and iOS takes the keyboard down.
        screen.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3)
        screen.noteBottomCover(220)
        clock.advance(by: 0.2)
        screen.noteBottomCover(0)
        clock.advance(by: 0.5)
        XCTAssertEqual(sent, [], "a size went before the keyboard settled at the new width")

        // The landscape keyboard comes back, and the chrome settles on it.
        screen.noteBottomCover(140)
        screen.noteBottomCover(76)
        clock.advance(by: 0.5)
        clock.advance(by: 0.5)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertTrue(policy.isKeyboardCovering, "the rows aren't the ones above the keyboard")
        XCTAssertGreaterThan(policy.rows, 1)
        XCTAssertEqual(sent, [policy.clientSize], "the turn sent tmux more than one size")
        await model.stop()
    }

    /// The screen on show claims the viewport with every size it lays out, the turn's too: the claim waits as well.
    func testATurnThatClaimsTheViewportWaitsForTheKeyboardToo() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }
        let screen = model.terminalScreenAdapter

        screen.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3, claimActiveViewport: true)
        screen.noteBottomCover(0)
        clock.advance(by: 0.5)
        XCTAssertEqual(sent, [], "a claimed size went under the other orientation's keyboard")
        screen.noteBottomCover(140)
        clock.advance(by: 0.5)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertTrue(policy.isKeyboardCovering)
        XCTAssertEqual(sent, [policy.clientSize])
        await model.stop()
    }

    /// The keyboard may not come back after the turn: the program's rows go with none after a while.
    func testATurnWhoseKeyboardStaysDownSendsTheRowsWithNone() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }

        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3)
        model.terminalScreenAdapter.noteBottomCover(0)
        clock.advance(by: 1.4)
        XCTAssertEqual(sent, [], "the rows went before the keyboard had a chance to come back")
        clock.advance(by: 0.2)
        clock.advance(by: 0.5)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertFalse(policy.isKeyboardCovering)
        XCTAssertEqual(sent, [policy.clientSize])
        await model.stop()
    }

    /// A session stopped while a turn is held sends nothing when the wait runs out: the size goes through
    /// `prepareInitialViewport`, which does nothing once stopped.
    func testATurnHeldWhenTheSessionStopsSendsNothing() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }

        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3)
        model.terminalScreenAdapter.noteBottomCover(0)
        await model.stop()
        clock.advance(by: 2)
        clock.advance(by: 0.5)
        XCTAssertEqual(sent, [], "a stopped session sent the held size")
    }

    /// With the keyboard down a turn's size goes through the usual settling wait alone.
    func testATurnWithTheKeyboardDownIsNotHeld() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 0)
        var sent: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sent.append($0) }

        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3)
        clock.advance(by: 0.2)
        XCTAssertEqual(sent, [try XCTUnwrap(model.clientSizePolicy).clientSize])
        await model.stop()
    }

    /// A portrait session whose one pane is on its alternate screen, with the keyboard covering `cover` points.
    private func fullScreenProgramModel(cover: CGFloat) async throws -> (TmuxScreenModel, ManualClientSizeClock) {
        let transport = ForegroundInactiveTransport(isActive: true)
        let clock = ManualClientSizeClock()
        let model = TmuxScreenModel(
            target: makeTarget(),
            sessionInstanceID: UUID(),
            transportFactory: { _ in transport },
            onRuntimeStateChange: { _ in },
            clientSizeScheduler: clock.scheduler
        )
        model.tallScreenEnabled = true
        model.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3)
        try await waitUntil("transport did not start") {
            await transport.didStart()
        }
        try await settleSinglePane(model, clock)
        model.alternateScreenMonitor.run = { _ in "%1 1\n" }
        try XCTUnwrap(model.session).onPaneScrollRouteChange?(1, .altScreenCursor)
        try await waitUntil("the pane never went to its alternate screen") {
            await MainActor.run { model.clientSizePolicy?.focusedPaneOnAlternateScreen == true }
        }
        model.terminalScreenAdapter.noteBottomCover(cover)
        clock.advance(by: 1)
        return (model, clock)
    }
}
