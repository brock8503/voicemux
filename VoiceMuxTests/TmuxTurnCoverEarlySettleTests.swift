import XCTest

@testable import VoiceMux

/// Turned back to a width the keyboard has settled at before, the rows above it go as soon as it covers what it did
/// there, not 0.3 s later; any other cover still waits, as the other orientation's can come first.
@MainActor
extension TmuxScreenModelForegroundActiveCheckTests {
    func testATurnBackSendsTheRowsAtOnceWhenTheKeyboardCoversWhatItDidAtThatWidth() async throws {
        let sent = try await turnedBackFromLandscape()
        let model = sent.model, clock = sent.clock

        sent.screen.noteBottomCover(62)
        clock.advance(by: 0.06)
        sent.screen.noteBottomCover(206)
        clock.advance(by: 0.005)
        XCTAssertEqual(sent.sizes.count, sent.before, "a size went under a cover the keyboard didn't settle at")
        sent.screen.noteBottomCover(300)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertTrue(policy.isKeyboardCovering)
        XCTAssertEqual(Array(sent.sizes.dropFirst(sent.before)), [policy.clientSize], "the rows waited for the quiet")
        clock.advance(by: 2)
        XCTAssertEqual(sent.sizes.count, sent.before + 1, "the turn back sent tmux more than one size")
        await model.stop()
    }

    func testATurnBackUnderAnotherCoverStillWaitsForTheKeyboardToSettle() async throws {
        let sent = try await turnedBackFromLandscape()
        let model = sent.model, clock = sent.clock

        sent.screen.noteBottomCover(250)
        clock.advance(by: 0.29)
        XCTAssertEqual(sent.sizes.count, sent.before, "a cover the keyboard never settled at sent the rows early")
        clock.advance(by: 0.02)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(Array(sent.sizes.dropFirst(sent.before)), [policy.clientSize])
        await model.stop()
    }

    /// The keyboard can still move after the match (another keyboard, a bar shown): that cover's rows go too.
    func testACoverAfterAnEarlyTurnBackSendsItsRowsToo() async throws {
        let sent = try await turnedBackFromLandscape()
        let model = sent.model, clock = sent.clock

        sent.screen.noteBottomCover(300)
        XCTAssertEqual(sent.sizes.count, sent.before + 1)
        sent.screen.noteBottomCover(150)
        clock.advance(by: 0.5)
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertTrue(policy.isKeyboardCovering)
        let after = Array(sent.sizes.dropFirst(sent.before))
        XCTAssertEqual(after.count, 2, "the later cover's rows didn't go once")
        XCTAssertEqual(after.last, policy.clientSize)
        XCTAssertNotEqual(after.first, after.last, "the later cover sent the matched rows again")
        await model.stop()
    }

    /// Turned back before the landscape keyboard settled: the wait ends on the match, and tmux, which never had
    /// the landscape rows, hears only the screen's claim of the size it already has, once.
    func testATurnBackDuringTheWaitEndsItOnTheMatchWithOnlyTheClaim() async throws {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        var sizes: [TmuxSessionController.ClientSize] = []
        model.onClientSizeSent = { sizes.append($0) }
        let screen = model.terminalScreenAdapter

        screen.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3, claimActiveViewport: true)
        screen.noteBottomCover(220)
        screen.noteBottomCover(0)
        clock.advance(by: 0.5)
        screen.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3, claimActiveViewport: true)
        screen.noteBottomCover(62)
        screen.noteBottomCover(206)
        screen.noteBottomCover(300)
        XCTAssertNil(model.turnCoverSettle, "the wait went on past the match")
        let policy = try XCTUnwrap(model.clientSizePolicy)
        XCTAssertEqual(sizes, [policy.clientSize], "the claim didn't go at once with the size tmux had")
        clock.advance(by: 2)
        XCTAssertEqual(sizes.count, 1, "tmux heard more than the claim for a turn that came back early")
        await model.stop()
    }

    /// A turned-back model and its clock, the sizes sent so far, how many there were at the turn back, and the
    /// screen to note covers on.
    @MainActor
    final class SentSizes {
        var sizes: [TmuxSessionController.ClientSize] = []
        var before = 0
        let model: TmuxScreenModel
        let clock: ManualClientSizeClock
        var screen: TmuxTerminalScreenAdapter { model.terminalScreenAdapter }

        init(model: TmuxScreenModel, clock: ManualClientSizeClock) {
            self.model = model
            self.clock = clock
        }
    }

    /// Portrait with the keyboard covering 300 points, turned to landscape, where the keyboard settles at 76; then
    /// turned back, with the portrait size held for the keyboard, as the screen on show claims each size.
    private func turnedBackFromLandscape() async throws -> SentSizes {
        let (model, clock) = try await fullScreenProgramModel(cover: 300)
        let sent = SentSizes(model: model, clock: clock)
        model.onClientSizeSent = { sent.sizes.append($0) }

        sent.screen.prepareInitialViewport(size: CGSize(width: 900, height: 300), scale: 3, claimActiveViewport: true)
        sent.screen.noteBottomCover(220)
        sent.screen.noteBottomCover(0)
        clock.advance(by: 0.5)
        sent.screen.noteBottomCover(140)
        sent.screen.noteBottomCover(76)
        clock.advance(by: 0.5)
        XCTAssertEqual(sent.sizes.count, 1, "landscape didn't settle on one size")
        sent.screen.prepareInitialViewport(size: CGSize(width: 420, height: 756), scale: 3, claimActiveViewport: true)
        XCTAssertNotNil(model.turnCoverSettle, "the turn back wasn't held for the keyboard")
        sent.before = sent.sizes.count
        return sent
    }
}
