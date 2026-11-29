import XCTest
@testable import VoiceMux

/// UI-test settings can arrive as launch arguments, for clouds that pass arguments but not environment variables.
final class VoiceMuxProcessEnvironmentTests: XCTestCase {
    func testLaunchArgumentPairsAddVoiceMuxSettings() {
        let merged = VoiceMuxProcessEnvironment.merging(
            environment: ["HOME": "/home"],
            arguments: ["/app/VoiceMux", "-VOICEMUX_UI_TESTING", "1", "-VOICEMUX_UI_TEST_AGENT_SCRIPT", "echo"]
        )
        XCTAssertEqual(merged, ["HOME": "/home", "VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_AGENT_SCRIPT": "echo"])
    }

    func testTheEnvironmentWinsOverAnArgument() {
        let merged = VoiceMuxProcessEnvironment.merging(
            environment: ["VOICEMUX_UI_TEST_AGENT_SCRIPT": "from-env"],
            arguments: ["/app/VoiceMux", "-VOICEMUX_UI_TEST_AGENT_SCRIPT", "from-args"]
        )
        XCTAssertEqual(merged["VOICEMUX_UI_TEST_AGENT_SCRIPT"], "from-env")
    }

    func testOtherArgumentsAreIgnored() {
        let merged = VoiceMuxProcessEnvironment.merging(
            environment: [:],
            arguments: ["/app/VoiceMux", "-AppleLanguages", "(fr)", "-NSDoubleLocalizedStrings", "YES", "plain"]
        )
        XCTAssertEqual(merged, [:])
    }

    func testAJSONValueAndASettingWithoutAValue() {
        let merged = VoiceMuxProcessEnvironment.merging(
            environment: [:],
            arguments: [
                "/app/VoiceMux", "-VOICEMUX_UI_TEST_TMUX_WINDOWS", #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
                "-VOICEMUX_UI_TEST_INPUT_READY",
            ]
        )
        XCTAssertEqual(merged["VOICEMUX_UI_TEST_TMUX_WINDOWS"], #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#)
        XCTAssertNil(merged["VOICEMUX_UI_TEST_INPUT_READY"], "a setting needs a value")
    }
}
