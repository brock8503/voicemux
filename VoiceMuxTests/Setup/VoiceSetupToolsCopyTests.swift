import XCTest
@testable import VoiceMux

/// What the Voice step's tools section says: what the button waits for, and what Full control changes.
@MainActor
final class VoiceSetupToolsCopyTests: XCTestCase {
    func testTheButtonSaysItWaitsForAKey() {
        XCTAssertEqual(VoiceSyncSections.syncTitle(hasKey: false), "Paste an API Key First")
        XCTAssertEqual(VoiceSyncSections.syncTitle(hasKey: true), "Add VoiceMux's Tools")
    }

    func testTheKeyNoteSaysWhetherTheKeyIsKept() {
        XCTAssertEqual(
            VoiceSyncSections.keyNote(hasSavedKey: false),
            "Used to give the agent VoiceMux's tools. Kept on this iPhone only if you turn on Remember this key."
        )
        XCTAssertEqual(VoiceSyncSections.keyNote(hasSavedKey: true), "Using the key saved on this iPhone.")
    }

    func testFullControlSaysWhetherTheTmuxToolGoes() {
        XCTAssertTrue(VoiceSyncSections.fullControlNote(isOn: false).contains("left out"))
        XCTAssertTrue(VoiceSyncSections.fullControlNote(isOn: true).contains("goes too"))
    }

    func testThePlanReadsAsCounts() {
        XCTAssertEqual(VoiceSyncPlanSection.summary(added: 23, updated: 0, detached: 0), "Adds 23 tools.")
        XCTAssertEqual(VoiceSyncPlanSection.summary(added: 1, updated: 0, detached: 0), "Adds 1 tool.")
        XCTAssertEqual(VoiceSyncPlanSection.summary(added: 0, updated: 2, detached: 1), "Updates 2 tools, detaches 1.")
        XCTAssertNil(VoiceSyncPlanSection.summary(added: 0, updated: 0, detached: 0))
    }
}
