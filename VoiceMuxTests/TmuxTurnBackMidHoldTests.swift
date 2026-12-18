import XCTest

@testable import VoiceMux

/// Turned back to portrait while landscape's keyboard wait is still running, before the portrait keyboard has said
/// where it covers: that wait was for landscape's keyboard, and ran out under portrait with landscape's cover.
@MainActor
extension TmuxScreenModelForegroundActiveCheckTests {
    func testATurnBackMidWaitSendsOnlyThePortraitRowsWhenLandscapesWaitRunsOutFirst() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sizes: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sizes.append($0) }
        let screen = model.terminalScreenAdapter

        screen.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3, claimActiveViewport: true)
        screen.noteBottomCover(220)
        screen.noteBottomCover(0)
        clock.advance(by: 0.5)
        screen.noteBottomCover(140)
        screen.noteBottomCover(76)
        clock.advance(by: 0.1)
        screen.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3, claimActiveViewport: true)
        clock.advance(by: 0.25)
        XCTAssertEqual(sizes, [], "landscape's wait sent the portrait rows under landscape's keyboard")
        screen.noteBottomCover(62)
        screen.noteBottomCover(206)
        screen.noteBottomCover(300)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(sizes, [policy.clientSize], "the portrait rows didn't go at once on the keyboard's match")
        clock.advance(by: 2)
        XCTAssertEqual(sizes.count, 1, "tmux heard more than one size for a turn that came back")
        XCTAssertEqual(model.settledCovers[420], 300, "portrait kept landscape's cover as where its keyboard rests")
        await model.stop()
    }

    /// Turned back so quickly the keyboard never moved from where it rests in portrait: nothing will come to end the
    /// wait, so the size goes at once.
    func testATurnBackUnderTheCoverItSettledAtGoesAtOnce() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sizes: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sizes.append($0) }
        let screen = model.terminalScreenAdapter

        screen.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3, claimActiveViewport: true)
        clock.advance(by: 0.1)
        screen.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3, claimActiveViewport: true)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(sizes, [policy.clientSize], "the turn back waited on a keyboard that never moved")
        XCTAssertNil(model.turnCoverSettle)
        clock.advance(by: 2)
        XCTAssertEqual(sizes.count, 1)
        await model.stop()
    }
}
