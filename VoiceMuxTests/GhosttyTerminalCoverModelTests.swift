import XCTest
@testable import VoiceMux

final class GhosttyTerminalCoverModelTests: XCTestCase {
    /// The portrait toolbar row: the 46 pt key group, 4 pt above it and 4 pt below it.
    private let portraitToolbar: CGFloat = 54
    private let portraitHomeIndicator: CGFloat = 34
    private let portrait = GhosttyPhoneChromeLayout(screenSize: CGSize(width: 440, height: 956))
    private let landscape = GhosttyPhoneChromeLayout(screenSize: CGSize(width: 956, height: 440))

    func testTheToolbarChromeIsTheKeyRowWithItsPadding() {
        XCTAssertEqual(GhosttyTerminalCoverModel.toolbarChromeHeight(portrait), portraitToolbar)
        XCTAssertEqual(GhosttyTerminalCoverModel.toolbarChromeHeight(landscape), 52)
    }

    func testWithNothingUpTheToolbarAndTheHomeIndicatorCover() {
        let model = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 0,
            bottomChromeHeight: portraitToolbar,
            homeIndicatorHeight: portraitHomeIndicator
        )
        XCTAssertEqual(model.coverHeight, 88)
    }

    func testTheKeyboardCoversFromTheScreensEdgeWithTheToolbarOnTop() {
        let model = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 336,
            bottomChromeHeight: portraitToolbar,
            homeIndicatorHeight: portraitHomeIndicator
        )
        XCTAssertEqual(model.coverHeight, 390)
    }

    func testTheComposerCoversWhatItAddsToTheChrome() {
        let model = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 0,
            bottomChromeHeight: 120,
            homeIndicatorHeight: portraitHomeIndicator
        )
        XCTAssertEqual(model.coverHeight, 154)
    }

    /// The composer's own keyboard covers as the terminal's does: the overlap counts whoever owns the keyboard,
    /// with the composer's height on top of it.
    func testTheComposersKeyboardAndTheComposerTogether() {
        let model = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 336,
            bottomChromeHeight: 120,
            homeIndicatorHeight: portraitHomeIndicator
        )
        XCTAssertEqual(model.coverHeight, 456)
    }

    /// A hardware keyboard's shortcut bar is shorter than the home indicator's inset, which still holds.
    func testAShortOverlapNeverUncoversTheHomeIndicator() {
        let model = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 20,
            bottomChromeHeight: portraitToolbar,
            homeIndicatorHeight: portraitHomeIndicator
        )
        XCTAssertEqual(model.coverHeight, 88)
    }

    func testLandscapeKeyboardAndComposer() {
        let toolbar = GhosttyTerminalCoverModel.toolbarChromeHeight(landscape)
        let keyboardOnly = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 209,
            bottomChromeHeight: toolbar,
            homeIndicatorHeight: 21
        )
        XCTAssertEqual(keyboardOnly.coverHeight, 261)
        let both = GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: 209,
            bottomChromeHeight: 98,
            homeIndicatorHeight: 21
        )
        XCTAssertEqual(both.coverHeight, 307)
    }
}
