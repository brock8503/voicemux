import XCTest
@testable import Remux

final class AgentAutoScrollPolicyTests: XCTestCase {
    func testFollowsWhenNearBottom() {
        XCTAssertTrue(AgentAutoScrollPolicy.shouldFollow(isNearBottom: true, newItemIsFromUser: false))
    }

    func testDoesNotFollowWhenUserScrolledUp() {
        XCTAssertFalse(AgentAutoScrollPolicy.shouldFollow(isNearBottom: false, newItemIsFromUser: false))
    }

    func testFollowsWhenUserSends() {
        XCTAssertTrue(AgentAutoScrollPolicy.shouldFollow(isNearBottom: false, newItemIsFromUser: true))
    }
}
