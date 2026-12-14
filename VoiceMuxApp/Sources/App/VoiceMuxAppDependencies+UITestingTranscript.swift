#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The canned tmux attach UI tests get when they ask for no simulated server.
extension VoiceMuxAppDependencies {
    /// `uiTestingTransportChunks(viewport:sessionName:)` for the session `target` opens.
    static func uiTestingTransportChunks(viewport: TmuxControlViewport?, for target: SessionTarget) -> [Data] {
        uiTestingTransportChunks(viewport: viewport, sessionName: target.workspace.sessionName)
    }

    /// The canned attach to `sessionName`, in a window of the client's size, as tmux sizes the window for its only
    /// client; `VOICEMUX_UI_TEST_TMUX_FIXED_SIZE=1` keeps it 83x44 whatever the client's size, as another client
    /// would. It attaches under the workspace's own name: the app adopts the name tmux attaches under.
    static func uiTestingTransportChunks(
        viewport: TmuxControlViewport?,
        sessionName: String,
        environment: [String: String] = VoiceMuxProcessEnvironment.current
    ) -> [Data] {
        guard environment["VOICEMUX_UI_TEST_INPUT_READY"] == "1" else {
            return []
        }
        guard environment["VOICEMUX_UI_TEST_TMUX_FIXED_SIZE"] != "1",
              let viewport, viewport.columns > 0, viewport.rows > 0
        else { return [uiTestingTmuxTranscript(sessionName: sessionName)] }
        return [uiTestingTmuxTranscript(columns: viewport.columns, rows: viewport.rows, sessionName: sessionName)]
    }
}
#endif
