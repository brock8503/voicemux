import XCTest
@testable import VoiceMux

/// What the Voice step's tools section says: what the button waits for, and what Full control changes.
@MainActor
final class VoiceSetupToolsCopyTests: XCTestCase {
    func testTheButtonSaysItWaitsForAKey() {
        XCTAssertEqual(VoiceSyncSections.syncTitle(hasKey: false), "Paste an API Key First")
        XCTAssertEqual(VoiceSyncSections.syncTitle(hasKey: true), "Add VoiceMux's Tools")
    }

    func testFullControlSaysWhetherTheTmuxToolGoes() {
        XCTAssertTrue(VoiceSyncSections.fullControlNote(isOn: false).contains("left out"))
        XCTAssertTrue(VoiceSyncSections.fullControlNote(isOn: true).contains("goes too"))
    }
}
