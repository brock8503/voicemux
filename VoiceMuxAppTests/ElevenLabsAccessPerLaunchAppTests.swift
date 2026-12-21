import UIKit
import XCTest
@testable import VoiceMux

/// Each in-process launch reads its own ElevenLabs key and agent stand-in (`TestReset` makes `ElevenLabsAccess.shared`
/// again), as each XCUITest launch did in a new process. The two tests set opposite states; whichever runs second
/// fails if the first one's access is kept.
@MainActor
final class ElevenLabsAccessPerLaunchAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testALaunchWithAKeyAndARefusingAgentSeesBoth() {
        AgentAppLaunch.launch(script: "echo", opensTerminal: false, environment: [
            "VOICEMUX_UI_TEST_ELEVENLABS_KEY": "saved", "VOICEMUX_UI_TEST_ELEVENLABS_AGENT": "refuses"
        ])
        XCTAssertEqual(storedKey(), .some(ElevenLabsUITestFakes.savedKey), "the access has no key")
        XCTAssertEqual(saveStatus(), 403, "the agent didn't refuse the save")

        guard let row = openSettingsPromptRow(keyState: "elevenlabs.settings.key.saved") else { return }
        guard let saved = AXDriver.find("elevenlabs.settings.key.saved")?.accessibilityLabel else {
            return XCTFail("the saved key row has no label")
        }
        XCTAssertTrue(saved.contains("Saved on this iPhone"), "the key row says: \(saved)")
        XCTAssertNil(AXDriver.find("elevenlabs.settings.key"), "Settings offers a key field with a key saved")
        let opens = AppHarness.spin(timeout: 5) {
            AXDriver.find("elevenlabs.settings.prompt").map(AXDriver.isEnabled) == true
        }
        XCTAssertTrue(opens, "Settings' Agent Prompt row didn't open up with a key")
        guard let label = AXDriver.find("elevenlabs.settings.prompt")?.accessibilityLabel else {
            return XCTFail("the Agent Prompt row has no label")
        }
        XCTAssertFalse(label.contains("Needs a key"), "the row says: \(label)")
        XCTAssertTrue(row.accessibilityTraits.contains(.button), "the row isn't a button")
    }

    func testBLaunchWithNoKeyAndASavingAgentSeesBoth() {
        AgentAppLaunch.launch(script: "echo", opensTerminal: false, environment: [
            "VOICEMUX_UI_TEST_ELEVENLABS_AGENT": "ok"
        ])
        XCTAssertEqual(storedKey(), .some(nil), "the access kept a key from an earlier launch")
        XCTAssertEqual(saveStatus(), 200, "the agent refused the save")

        guard let row = openSettingsPromptRow(keyState: "elevenlabs.settings.key") else { return }
        XCTAssertTrue(
            AXDriver.textInput("elevenlabs.settings.key") is UITextField, "the key field isn't a text field"
        )
        XCTAssertNil(AXDriver.find("elevenlabs.settings.key.saved"), "Settings says a key is saved")
        XCTAssertTrue(row.accessibilityTraits.contains(.button), "the row isn't a button")
        XCTAssertFalse(AXDriver.isEnabled(row), "the row opens without a key")
        guard let label = row.accessibilityLabel else { return XCTFail("the Agent Prompt row has no label") }
        XCTAssertTrue(label.contains("Needs a key"), "the row says: \(label)")
    }

    /// Settings from the library, scrolled to `keyState` (the key field, or the saved key's row: either is shown once
    /// the section has looked for a key) and then to the Agent Prompt row, settled.
    private func openSettingsPromptRow(keyState: String) -> NSObject? {
        XCTAssertTrue(TouchDriver.tap("library.settings", timeout: 20), "no Settings button")
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")
        XCTAssertNotNil(AXDriver.scroll("settings.form", untilFinds: keyState), "no \(keyState)")
        guard let row = AXDriver.scroll("settings.form", untilFinds: "elevenlabs.settings.prompt") else {
            XCTFail("no Agent Prompt row")
            return nil
        }
        AXDriver.scrollToVisible(row)
        guard let settled = AXDriver.waitForSettled("elevenlabs.settings.prompt", timeout: 2) else {
            XCTFail("the Agent Prompt row never settled")
            return nil
        }
        return settled
    }

    /// The key the shared access's store holds: `.some(nil)` for none, nil if the read didn't finish.
    private func storedKey() -> String?? {
        let store = ElevenLabsAccess.shared.keyStore
        let box = ResultBox<String?>()
        Task { @MainActor in box.value = .some((try? await store.apiKey()) ?? nil) }
        AppHarness.spin(timeout: 3) { box.value != nil }
        return box.value
    }

    /// The status the shared access's agent answers a save (a PATCH) with, nil if it didn't answer.
    private func saveStatus() -> Int? {
        let http = ElevenLabsAccess.shared.http
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/convai/agents/agent_test")!)
        request.httpMethod = "PATCH"
        let box = ResultBox<Int>()
        Task { @MainActor in box.value = try? await http.send(request).1.statusCode }
        AppHarness.spin(timeout: 3) { box.value != nil }
        return box.value
    }
}

@MainActor
private final class ResultBox<Value> {
    var value: Value?
}
