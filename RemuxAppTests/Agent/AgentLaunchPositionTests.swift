import XCTest
@testable import Remux

@MainActor
final class AgentLaunchPositionTests: XCTestCase {
    private let portrait = CGSize(width: 440, height: 860)

    func testDefaultIsTopTrailing() {
        XCTAssertEqual(AgentLaunchPosition.default.center(in: portrait), CGPoint(x: 440 - 12 - 19, y: 8 + 18))
    }

    func testDropSnapsToNearerEdgeKeepingHeight() {
        let left = AgentLaunchPosition.snapped(center: CGPoint(x: 150, y: 300), in: portrait)
        XCTAssertEqual(left, AgentLaunchPosition(side: .leading, top: 282))
        XCTAssertEqual(left.center(in: portrait), CGPoint(x: 12 + 19, y: 300))

        XCTAssertEqual(AgentLaunchPosition.snapped(center: CGPoint(x: 300, y: 300), in: portrait).side, .trailing)
    }

    func testDropIsClampedToSafeAreaAndAboveToolbar() {
        let high = AgentLaunchPosition.snapped(center: CGPoint(x: 400, y: -50), in: portrait)
        XCTAssertEqual(high.top, AgentLaunchPosition.margin)

        let low = AgentLaunchPosition.snapped(center: CGPoint(x: 400, y: 900), in: portrait)
        XCTAssertEqual(low.top + AgentLaunchPosition.buttonSize.height, 860 - AgentLaunchPosition.bottomReserve)
    }

    func testStoredHeightIsClampedInASmallerArea() {
        // A place chosen in portrait, read back with the keyboard up, stays above the toolbar.
        let position = AgentLaunchPosition(side: .leading, top: 700)
        let center = position.center(in: CGSize(width: 440, height: 500))
        XCTAssertEqual(center.y + AgentLaunchPosition.buttonSize.height / 2, 500 - AgentLaunchPosition.bottomReserve)
    }

    func testStoreKeepsOnePositionPerOrientation() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AgentLaunchPositionTests"))
        defaults.removePersistentDomain(forName: "AgentLaunchPositionTests")
        addTeardownBlock { defaults.removePersistentDomain(forName: "AgentLaunchPositionTests") }

        let store = AgentLaunchPositionStore(defaults: defaults)
        store.set(AgentLaunchPosition(side: .leading, top: 200), for: .portrait)

        let reloaded = AgentLaunchPositionStore(defaults: defaults)
        XCTAssertEqual(reloaded.position(for: .portrait), AgentLaunchPosition(side: .leading, top: 200))
        XCTAssertEqual(reloaded.position(for: .landscape), .default)
        XCTAssertNotNil(defaults.data(forKey: "agent.launch.position.portrait"))
        XCTAssertEqual(AgentLaunchPosition.Orientation(size: CGSize(width: 900, height: 400)), .landscape)
    }
}
