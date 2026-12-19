import XCTest
@testable import VoiceMux

/// `redraw_delay=<ms>`: how long after a resize the panes' programs start their redraw, so a UI test can put the
/// reprint's start past the client's recapture and the redraw hold's quiet window.
final class SimulatedTmuxRedrawDelayTests: XCTestCase {
    typealias Redraw = SimulatedTmuxServer.Redraw

    func testTheItemSetsTheDelayAndABadValueKeepsTheDefault() {
        XCTAssertEqual(Redraw(list: "redraw_delay=400").redrawDelay, .milliseconds(400))
        XCTAssertEqual(Redraw(list: "redraw_delay=0").redrawDelay, Redraw().redrawDelay)
        XCTAssertEqual(Redraw(list: "redraw_delay=x").redrawDelay, Redraw().redrawDelay)
        XCTAssertEqual(Redraw().redrawDelay, .milliseconds(150))
    }

    func testTheResizeReprintStartsAfterTheDelay() {
        var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
        tmux.redraw = Redraw(list: "reprint_on_resize,sync_block=2550,redraw_delay=400")
        let redraws = tmux.redrawAfterResize()
        XCTAssertEqual(redraws.first?.0, .milliseconds(400))
        XCTAssertTrue(redraws.first?.1.contains(SimulatedTmuxServer.beginSynchronizedUpdate) == true)
    }
}
