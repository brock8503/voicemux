import XCTest

@testable import VoiceMux

final class AgentSheetChromeFadeTests: XCTestCase {
    /// The sheet's breadcrumbs and the terminal's are never both visible: dragging voice down, the sheet's fade out
    /// over one stretch of the drag and the terminal's fade in over a later one.
    func testNeverBothVisible() {
        for step in 0...1000 {
            let progress = Double(step) / 1000
            let fade = AgentSheetChromeFade(progress: progress)
            XCTAssertFalse(fade.sheet > 0 && fade.terminal > 0, "both show at progress \(progress): \(fade)")
            XCTAssert((0...1).contains(fade.sheet) && (0...1).contains(fade.terminal))
        }
    }

    func testEachRestShowsOnlyItsOwn() {
        XCTAssertEqual(AgentSheetChromeFade(progress: 0), AgentSheetChromeFade(sheet: 1, terminal: 0), "voice")
        XCTAssertEqual(AgentSheetChromeFade(progress: 1), AgentSheetChromeFade(sheet: 0, terminal: 1), "the drawer")
        XCTAssertEqual(AgentSheetChromeFade(progress: -0.2), AgentSheetChromeFade(progress: 0))
        XCTAssertEqual(AgentSheetChromeFade(progress: 1.4), AgentSheetChromeFade(progress: 1))
    }

    /// The sheet's go first, and the terminal's start only once those are fully gone.
    func testTheSheetsFadeBeforeTheTerminalsAppear() {
        XCTAssertGreaterThan(AgentSheetChromeFade(progress: 0.15).sheet, 0)
        XCTAssertLessThan(AgentSheetChromeFade(progress: 0.15).sheet, 1)
        XCTAssertEqual(AgentSheetChromeFade(progress: 0.35).sheet, 0)
        XCTAssertEqual(AgentSheetChromeFade(progress: 0.35).terminal, 0)
        XCTAssertGreaterThan(AgentSheetChromeFade(progress: 0.55).terminal, 0)
    }

    /// The progress from the sheet's top: 0 at the voice screen's height, 1 at the drawer's.
    func testProgressFromTheSheetsTop() {
        XCTAssertEqual(AgentSheetChromeFade.progress(sheetTop: 60, largeTop: 60, mediumTop: 440), 0)
        XCTAssertEqual(AgentSheetChromeFade.progress(sheetTop: 250, largeTop: 60, mediumTop: 440), 0.5)
        XCTAssertEqual(AgentSheetChromeFade.progress(sheetTop: 500, largeTop: 60, mediumTop: 440), 1)
    }

    /// A sheet at the voice screen's height shows only its own row once it shows voice, even before the voice
    /// screen's height is known, and none while it still shows the drawer there.
    func testASheetAtFullHeightShowsItsOwnRowOnceItShowsVoice() {
        let screen: CGFloat = 874
        // Before the voice screen's height is known its estimate stands in, a point or two off.
        let atTop = AgentSheetChromeFade(sheetTop: 62, showsVoice: true, largeTop: nil, screenHeight: screen)
        XCTAssertGreaterThan(atTop.sheet, 0.95)
        XCTAssertEqual(atTop.terminal, 0)
        XCTAssertEqual(AgentSheetChromeFade(sheetTop: 62, showsVoice: true, largeTop: 62, screenHeight: screen), .voice)
        let drawerThere = AgentSheetChromeFade(sheetTop: 62, showsVoice: false, largeTop: nil, screenHeight: screen)
        XCTAssertEqual(drawerThere.sheet, 0)
        let atMedium = AgentSheetChromeFade(sheetTop: 437, showsVoice: true, largeTop: 62, screenHeight: screen)
        XCTAssertEqual(atMedium.sheet, 0)
    }
}
