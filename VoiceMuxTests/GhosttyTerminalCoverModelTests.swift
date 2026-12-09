import XCTest
@testable import VoiceMux

final class GhosttyTerminalCoverModelTests: XCTestCase {
    /// The portrait toolbar row: the 46 pt key group, 4 pt above it and 4 pt below it.
    private let portraitToolbar: CGFloat = 54
    private let portraitHomeIndicator: CGFloat = 34
    private let dock: CGFloat = 68
    private let portrait = GhosttyPhoneChromeLayout(screenSize: CGSize(width: 440, height: 956))
    private let landscape = GhosttyPhoneChromeLayout(screenSize: CGSize(width: 956, height: 440))

    private func model(
        keyboard: CGFloat = 0,
        chrome: CGFloat,
        home: CGFloat = 34,
        toolbar: CGFloat = 54,
        dock: CGFloat = 0
    ) -> GhosttyTerminalCoverModel {
        GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: keyboard,
            bottomChromeHeight: chrome,
            homeIndicatorHeight: home,
            toolbarChromeHeight: toolbar,
            dockReservation: dock
        )
    }

    func testTheToolbarChromeIsTheKeyRowWithItsPadding() {
        XCTAssertEqual(GhosttyTerminalCoverModel.toolbarChromeHeight(portrait), portraitToolbar)
        XCTAssertEqual(GhosttyTerminalCoverModel.toolbarChromeHeight(landscape), 52)
    }

    /// The agent's bar's place is kept wherever a bar can show, and not where none can.
    func testTheDocksPlaceIsReservedWhereADockCanShow() {
        XCTAssertEqual(GhosttyTerminalCoverModel.dockReservation(canShowDock: true), dock)
        XCTAssertEqual(GhosttyTerminalCoverModel.dockReservation(canShowDock: false), 0)
    }

    /// Only the screen in front hands its cover to its panes. One behind it can't have heard the keyboard, so what it
    /// last worked out may be stale; nor does its cover reach the front screen's panes, each screen's viewport taking
    /// its own.
    func testOnlyTheScreenInFrontSlidesItsPanes() {
        XCTAssertEqual(GhosttyTerminalCoverModel.paneCover(302, isSelected: true), 302)
        XCTAssertEqual(GhosttyTerminalCoverModel.paneCover(302, isSelected: false), 0)
        XCTAssertEqual(GhosttyTerminalCoverModel.paneCover(0, isSelected: true), 0)
    }

    func testWithNothingUpNothingCoversTheTerminal() {
        let toolbarOnly = model(chrome: portraitToolbar)
        XCTAssertEqual(toolbarOnly.terminalBottomInset, 88)
        XCTAssertEqual(toolbarOnly.coverHeight, 0)
    }

    /// The agent's bar's place is part of the terminal's inset, not a cover: nothing is hidden at rest, and the
    /// place stays whether the bar shows or not (it is laid out at its height either way).
    func testTheDocksPlaceIsInsetNotCover() {
        let withDock = model(chrome: portraitToolbar + dock, dock: dock)
        XCTAssertEqual(withDock.terminalBottomInset, 156)
        XCTAssertEqual(withDock.coverHeight, 0)
    }

    func testTheKeyboardCoversFromTheTerminalsBottomEdge() {
        XCTAssertEqual(model(keyboard: 336, chrome: portraitToolbar).coverHeight, 302)
        // The agent's bar rides up on the keyboard and adds nothing to what it covers.
        XCTAssertEqual(model(keyboard: 336, chrome: portraitToolbar + dock, dock: dock).coverHeight, 302)
    }

    /// A full-screen program's rows may reach into the agent's bar's clear top margin when the bar rides on the
    /// chrome, with the keyboard up; with no bar in the chrome the cover is the slide's.
    func testAFullScreenProgramReachesIntoTheAgentsBarsMargin() {
        let margin = AgentDockView.verticalMargin - GhosttyTerminalCoverModel.toolbarTopPadding
        let withBar = model(keyboard: 336, chrome: portraitToolbar + dock, dock: dock)
        XCTAssertEqual(withBar.programCover, withBar.coverHeight - margin)
        let noBar = model(keyboard: 336, chrome: portraitToolbar)
        XCTAssertEqual(noBar.programCover, noBar.coverHeight)
        // The bar's place reserved but not in the chrome (a composer or none shown): no margin to reach into.
        let reservedOnly = model(keyboard: 336, chrome: portraitToolbar, dock: dock)
        XCTAssertEqual(reservedOnly.programCover, reservedOnly.coverHeight)
        XCTAssertEqual(model(chrome: portraitToolbar + dock, dock: dock).programCover, 0, "nothing up covers nothing")
    }

    func testTheComposerCoversWhatItAddsToTheChrome() {
        XCTAssertEqual(model(chrome: 120).coverHeight, 66)
        XCTAssertEqual(model(chrome: 120 + dock, dock: dock).coverHeight, 66)
    }

    /// The composer's own keyboard covers as the terminal's does: the overlap counts whoever owns the keyboard,
    /// with the composer's height on top of it.
    func testTheComposersKeyboardAndTheComposerTogether() {
        XCTAssertEqual(model(keyboard: 336, chrome: 120).coverHeight, 368)
    }

    /// A hardware keyboard's shortcut bar is shorter than the home indicator's inset, which still holds.
    func testAShortOverlapNeverUncoversTheHomeIndicator() {
        XCTAssertEqual(model(keyboard: 20, chrome: portraitToolbar).coverHeight, 0)
    }

    func testLandscapeKeyboardAndComposer() {
        let toolbar = GhosttyTerminalCoverModel.toolbarChromeHeight(landscape)
        XCTAssertEqual(model(keyboard: 209, chrome: toolbar, home: 21, toolbar: toolbar).coverHeight, 188)
        XCTAssertEqual(model(keyboard: 209, chrome: 98, home: 21, toolbar: toolbar).coverHeight, 234)
    }

    /// With the keyboard down the position bar runs in the home indicator's inset, below the toolbar, 21 points up
    /// from the screen's foot; with none, 4 points up.
    func testThePositionBarRunsAtTheScreensFootWithTheKeyboardDown() {
        let toolbarOnly = model(chrome: portraitToolbar, dock: dock)
        XCTAssertEqual(toolbarOnly.positionBarBottom, toolbarOnly.terminalBottomInset - 21)
        XCTAssertGreaterThan(toolbarOnly.positionBarBottom, toolbarOnly.terminalBottomInset - portraitHomeIndicator)
        let noHomeIndicator = model(chrome: portraitToolbar, home: 0, dock: dock)
        XCTAssertEqual(noHomeIndicator.positionBarBottom, noHomeIndicator.terminalBottomInset - 4)
    }

    /// With the keyboard up, the terminal's or the composer's, the position bar runs along the keyboard's top
    /// edge, below the chrome riding on it.
    func testThePositionBarRunsAlongTheKeyboardsTopEdge() {
        let typing = model(keyboard: 336, chrome: 120, dock: dock)
        XCTAssertEqual(typing.positionBarBottom, typing.terminalBottomInset - 336)
        XCTAssertLessThan(typing.positionBarBottom, 0, "the bar runs below the terminal's bottom edge, behind the keyboard")
    }
}
