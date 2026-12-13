import XCTest
@testable import VoiceMux

/// The agent hears why `tmux` is refused and what to use instead; no setting turns full control on, so the
/// refusal must not send the user looking for one.
@MainActor
final class VoiceMuxToolRouterTmuxRefusalTests: XCTestCase {
    func testTheTmuxRefusalNamesNoSettingAndPointsToTheToolsThatWork() {
        let message = VoiceMuxToolRouter.tmuxUnavailableMessage

        XCTAssertFalse(message.contains("turn on full control"), message)
        XCTAssertTrue(message.contains("no setting turns it on"), message)
        let catalog = Set(VoiceMuxToolCatalog.all(fullControl: false).map(\.name))
        for tool in ["run_command", "send_keys"] {
            XCTAssertTrue(message.contains(tool), message)
            XCTAssertTrue(catalog.contains(tool), "\(tool) isn't offered")
        }
    }
}
