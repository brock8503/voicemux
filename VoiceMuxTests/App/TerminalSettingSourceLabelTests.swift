import XCTest
@testable import VoiceMux

/// What a Settings row says about where its value comes from.
final class TerminalSettingSourceLabelTests: XCTestCase {
    func testTmuxSourceSaysTmux() {
        let label = TerminalSettingSourceLabel.text(source: .tmux, tmuxValue: "Catppuccin Latte")
        XCTAssertEqual(label.primary, "tmux")
        XCTAssertNil(label.secondary)
    }

    func testThisDeviceShowsTheTmuxValueItOverrides() {
        let label = TerminalSettingSourceLabel.text(source: .thisDevice, tmuxValue: "Catppuccin Latte")
        XCTAssertEqual(label.primary, "This iPhone")
        XCTAssertEqual(label.secondary, "tmux: Catppuccin Latte")

        let alone = TerminalSettingSourceLabel.text(source: .thisDevice, tmuxValue: nil)
        XCTAssertEqual(alone.primary, "This iPhone")
        XCTAssertNil(alone.secondary)
    }

    func testBuiltInSaysDefault() {
        let label = TerminalSettingSourceLabel.text(source: .builtIn, tmuxValue: nil)
        XCTAssertEqual(label.primary, "Default")
        XCTAssertNil(label.secondary)
    }

    /// The only built-in value with a tmux value beside it is a tmux font this iPhone doesn't have.
    func testBuiltInBesideATmuxValueSaysTheTmuxValueIsNotOnThisIPhone() {
        let label = TerminalSettingSourceLabel.text(source: .builtIn, tmuxValue: "Fira Code")
        XCTAssertEqual(label.primary, "Default")
        XCTAssertEqual(label.secondary, "tmux: Fira Code isn't on this iPhone")
    }

    /// A tmux font this iPhone doesn't have can't be gone back to, so the row says why instead.
    func testThisDeviceBesideAMissingTmuxFontSaysItIsNotOnThisIPhone() {
        let label = TerminalSettingSourceLabel.text(source: .thisDevice, tmuxValue: "Fira Code", tmuxValueIsMissing: true)
        XCTAssertEqual(label.primary, "This iPhone")
        XCTAssertEqual(label.secondary, "tmux: Fira Code isn't on this iPhone")
        XCTAssertFalse(TerminalSettingSourceLabel.offersTmuxValue(source: .thisDevice, tmuxValue: "Fira Code", tmuxValueIsMissing: true))
        XCTAssertTrue(TerminalSettingSourceLabel.offersTmuxValue(source: .thisDevice, tmuxValue: "Fira Code", tmuxValueIsMissing: false))
        XCTAssertFalse(TerminalSettingSourceLabel.offersTmuxValue(source: .thisDevice, tmuxValue: nil, tmuxValueIsMissing: false))
        XCTAssertFalse(TerminalSettingSourceLabel.offersTmuxValue(source: .tmux, tmuxValue: "Fira Code", tmuxValueIsMissing: false))
    }
}
