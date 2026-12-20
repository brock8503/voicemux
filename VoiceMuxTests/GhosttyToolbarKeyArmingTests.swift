import XCTest
@testable import VoiceMux

/// The toolbar's armed keys: a modifier key is armed while its modifier is, wherever it sits and whoever listed it.
/// Replaces the retired UI test TmuxConfigToolbarUITests.testRepeatedModifierArmsBothCopies.
final class GhosttyToolbarKeyArmingTests: XCTestCase {
    private func item(_ id: String, _ key: TerminalToolbarKey, _ origin: InputSurfaceItem.Origin) -> InputSurfaceItem {
        InputSurfaceItem(id: id, label: key.rawValue, symbol: nil, origin: origin, action: .key(key))
    }

    func testAModifierTmuxListsTwiceShowsArmedInBothPlaces() {
        let first = item("tmux.0", .control, .tmux)
        let second = item("tmux.3", .control, .tmux)

        XCTAssertTrue(GhosttyToolbarKeyArming.isArmed(first, armedModifiers: .control))
        XCTAssertTrue(GhosttyToolbarKeyArming.isArmed(second, armedModifiers: .control))
        XCTAssertFalse(GhosttyToolbarKeyArming.isArmed(first, armedModifiers: []), "armed with nothing held")
        XCTAssertFalse(GhosttyToolbarKeyArming.isArmed(item("tmux.1", .alt, .tmux), armedModifiers: .control))
    }

    func testOnlyModifierKeysArm() {
        XCTAssertTrue(GhosttyToolbarKeyArming.isArmed(item("device.0", .control, .device), armedModifiers: .control))
        XCTAssertFalse(GhosttyToolbarKeyArming.isArmed(item("device.1", .escape, .device), armedModifiers: .control))
    }
}
