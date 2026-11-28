import Foundation

/// Under UI tests the agent's endless animations (the orb's breathing, the typing dots) hold still, as they do
/// under Reduce Motion: XCUITest waits for the app to go idle before each step, and an animation that never ends
/// keeps it from idling, which slowed every step on CI's runners. `VOICEMUX_UI_TEST_MOTION=1` keeps them moving
/// for a test about the motion itself. Release builds always move.
enum AgentUITestMotion {
    static let holdsStill: Bool = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        return environment["VOICEMUX_UI_TESTING"] == "1" && environment["VOICEMUX_UI_TEST_MOTION"] != "1"
        #else
        return false
        #endif
    }()
}
