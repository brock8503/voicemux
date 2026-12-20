import UIKit
import XCTest
@testable import VoiceMux

/// Home's own controls, read without leaving it.
@MainActor
final class HomeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// The gear is an icon only: VoiceOver says "Settings" (was part of VoiceMuxAppUITests'
    /// testToolbarKeysUpdateRetainedSimulatorTerminalAndFirstSlotOpensShortcuts).
    func testTheSettingsButtonIsNamedSettings() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        guard let gear = AXDriver.waitFor("library.settings", timeout: 5) else { return XCTFail("no Settings button") }
        let label = gear.accessibilityLabel ?? AXDriver.labels(inside: gear).first
        XCTAssertEqual(label, "Settings")
    }
}
