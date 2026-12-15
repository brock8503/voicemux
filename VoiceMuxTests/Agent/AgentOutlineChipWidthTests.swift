import XCTest
@testable import VoiceMux

/// The chip stays inside its place: a narrow split pane at a large text size shrinks it rather than pushing it off
/// the screen's left edge (tf113 read "eeds approval"). Over a window's tab it sits on top, at its own width.
final class AgentOutlineChipWidthTests: XCTestCase {
    private func outline(_ place: AgentOutline.Place) -> AgentOutline {
        AgentOutline(
            place: place,
            highlight: AgentHighlight(
                id: "t1", target: .pane("%0"), style: .approval, label: AgentHighlight.approvalLabel
            )
        )
    }

    func testAPanesChipFitsInsideThePane() {
        let pane = outline(.pane("%0"))
        XCTAssertEqual(pane.chipMaxWidth(in: CGSize(width: 190, height: 400)), 184)
        XCTAssertFalse(pane.chipKeepsItsWidth)
    }

    func testTheShownWindowsChipFitsInsideTheWindow() {
        XCTAssertEqual(outline(.shownWindow).chipMaxWidth(in: CGSize(width: 402, height: 600)), 396)
    }

    func testATabsChipKeepsItsOwnWidth() {
        let tab = outline(.windowTab)
        XCTAssertEqual(tab.chipMaxWidth(in: CGSize(width: 40, height: 20)), .infinity)
        XCTAssertTrue(tab.chipKeepsItsWidth)
    }

    func testAPlaceTooSmallForAnyChipGivesNoNegativeWidth() {
        XCTAssertEqual(outline(.pane("%0")).chipMaxWidth(in: CGSize(width: 4, height: 4)), 0)
    }
}
