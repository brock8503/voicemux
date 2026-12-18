import XCTest
@testable import VoiceMux

/// The scroll view's offset as the terminal puts a kept place back in a history printed again
/// (`GhosttyPlaceRebase`): the same rows under the finger, whatever their new numbers.
final class GhosttyPlaceRebaseTests: XCTestCase {
    private let cell: CGFloat = 10
    private let viewport: CGFloat = 440

    private func state(total: UInt64, offset: UInt64, cellOffset: Double = 0) -> GhosttySurfaceScrollState {
        GhosttySurfaceScrollState(total: total, offset: offset, len: 44, cellOffset: cellOffset)
    }

    private func maxOffset(_ state: GhosttySurfaceScrollState, travel: CGFloat = 0) -> CGFloat {
        GhosttyPaneScrollGeometry.documentHeight(
            viewportHeight: viewport, cellHeight: cell, state: state, gridTravel: travel > 0 ? travel : nil
        ) - viewport
    }

    private func rebase(sentRow: UInt64?, sentCellOffset: Double = 0, offsetY: CGFloat) -> GhosttyPlaceRebase {
        GhosttyPlaceRebase(
            sent: sentRow.map { GhosttyPaneScrollPosition(row: $0, cellOffset: sentCellOffset) },
            contentOffsetY: offsetY, cellHeight: cell
        )
    }

    func testAReprintWithMoreRowsAboveMovesTheOffsetDownByThem() {
        let restored = state(total: 241, offset: 136)
        let offsetY = rebase(sentRow: 96, offsetY: 960)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored), gridTravel: 0)
        XCTAssertEqual(offsetY, 1_360, accuracy: 0.001)
    }

    func testAReprintWithFewerRowsAboveMovesTheOffsetUpByThem() {
        let restored = state(total: 181, offset: 76, cellOffset: 0.5)
        let offsetY = rebase(sentRow: 96, sentCellOffset: 0.5, offsetY: 965)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored), gridTravel: 0)
        XCTAssertEqual(offsetY, 765, accuracy: 0.001)
    }

    /// The finger moved 7 points since the terminal was last told: the offset keeps them.
    func testAFingersMoveNotYetSentIsCarriedOn() {
        let restored = state(total: 241, offset: 136)
        let offsetY = rebase(sentRow: 96, offsetY: 953)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored), gridTravel: 0)
        XCTAssertEqual(offsetY, 1_353, accuracy: 0.001)
    }

    /// A bounce past the history's top stays that far past the restored place.
    func testABouncePastTheTopStaysPastThePlace() {
        let restored = state(total: 241, offset: 40)
        let offsetY = rebase(sentRow: 0, offsetY: -30)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored), gridTravel: 0)
        XCTAssertEqual(offsetY, 370, accuracy: 0.001)
    }

    /// With no position sent yet the offset is the restored place's own.
    func testWithNothingSentTheOffsetIsThePlaces() {
        let restored = state(total: 241, offset: 136, cellOffset: 0.25)
        let offsetY = rebase(sentRow: nil, offsetY: 500)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored), gridTravel: 0)
        XCTAssertEqual(offsetY, 1_362.5, accuracy: 0.001)
    }

    /// With the tall grid's travel in the document the history's rows are where they were: the same offset.
    func testTheTallGridsTravelLeavesAPlaceInTheHistoryWhereItIs() {
        let restored = state(total: 241, offset: 136)
        let offsetY = rebase(sentRow: 96, offsetY: 960)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored, travel: 140), gridTravel: 140)
        XCTAssertEqual(offsetY, 1_360, accuracy: 0.001)
    }

    func testTheSameNumbersLeaveTheOffsetAlone() {
        let restored = state(total: 201, offset: 96, cellOffset: 0.3)
        let offsetY = rebase(sentRow: 96, sentCellOffset: 0.3, offsetY: 963)
            .contentOffsetY(restored: restored, maxContentOffsetY: maxOffset(restored), gridTravel: 0)
        XCTAssertEqual(offsetY, 963, accuracy: 0.001)
    }
}
