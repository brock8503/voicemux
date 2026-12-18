import XCTest
@testable import VoiceMux

/// The preview drawer at its partial height covers the terminal's foot as the keyboard does, so the panes slide
/// their bottom rows up above its top edge.
final class PreviewDrawerCoverTests: XCTestCase {
    /// The portrait toolbar row with the home indicator below it, and nothing else up.
    private let restingInset: CGFloat = 54 + 34

    private func model(keyboard: CGFloat = 0, chrome: CGFloat = 54, dock: CGFloat = 0) -> GhosttyTerminalCoverModel {
        GhosttyTerminalCoverModel(
            softwareKeyboardOverlapHeight: keyboard,
            bottomChromeHeight: chrome + dock,
            homeIndicatorHeight: 34,
            toolbarChromeHeight: 54,
            dockReservation: dock
        )
    }

    /// The drawer reaches up from the screen's bottom edge to its own top edge, both in the window's points.
    func testTheDrawerReachesFromItsTopEdgeToTheScreensFoot() {
        XCTAssertEqual(GhosttyTerminalCoverModel.drawerOverlap(drawerTop: 478, screenBottom: 956), 478)
        XCTAssertEqual(GhosttyTerminalCoverModel.drawerOverlap(drawerTop: nil, screenBottom: 956), 0)
        XCTAssertEqual(GhosttyTerminalCoverModel.drawerOverlap(drawerTop: 980, screenBottom: 956), 0)
        XCTAssertEqual(GhosttyTerminalCoverModel.drawerOverlap(drawerTop: .nan, screenBottom: 956), 0)
    }

    /// The panes slide above the drawer's top edge: its overlap less what the terminal leaves below itself.
    func testThePanesSlideAboveTheDrawersTopEdge() {
        let resting = model()
        XCTAssertEqual(resting.coverHeight, 0)
        XCTAssertEqual(resting.paneSlideCover(drawerOverlap: 478), 478 - restingInset)
        let withDock = model(dock: 68)
        XCTAssertEqual(withDock.paneSlideCover(drawerOverlap: 478), 478 - restingInset - 68)
    }

    /// With no drawer up, or one too short to reach the terminal, the cover is the keyboard's and the composer's.
    func testWithNoDrawerTheCoverIsTheKeyboardsAlone() {
        let typing = model(keyboard: 336, chrome: 54)
        XCTAssertEqual(typing.paneSlideCover(drawerOverlap: 0), typing.coverHeight)
        XCTAssertEqual(typing.paneSlideCover(drawerOverlap: 40), typing.coverHeight)
        XCTAssertEqual(model().paneSlideCover(drawerOverlap: 40), 0)
    }

    /// The drawer and the keyboard together cover as much as the higher of the two, never their sum.
    func testTheDrawerAndTheKeyboardCoverAsTheHigherOfTheTwo() {
        let typing = model(keyboard: 336, chrome: 54)
        XCTAssertEqual(typing.paneSlideCover(drawerOverlap: 478), 478 - restingInset)
        XCTAssertEqual(typing.paneSlideCover(drawerOverlap: 300), typing.coverHeight)
    }
}
