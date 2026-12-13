import Foundation

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
/// `VOICEMUX_UI_TEST_SERVER_FAILURE_HOST` keeps a UI test's `VOICEMUX_UI_TEST_SERVER_FAILURE` to the server at that
/// host, so a failing server can be shown beside one that answers. Without it, every server fails.
enum UITestServerFailureScope {
    static func scoped<Failure>(
        _ failure: Failure?, to target: SessionTarget,
        environment: [String: String] = VoiceMuxProcessEnvironment.current
    ) -> Failure? {
        guard let host = environment["VOICEMUX_UI_TEST_SERVER_FAILURE_HOST"] else { return failure }
        return host == target.server.host ? failure : nil
    }
}
#endif
