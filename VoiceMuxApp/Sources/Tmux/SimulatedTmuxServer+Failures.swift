#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The commands the simulated server refuses with an `%error` reply, as a test's launch environment asks.
extension SimulatedTmuxServer {
    /// Whether tmux refuses `text`: a command named in `failingCommands` (`VOICEMUX_UI_TEST_TMUX_FAIL`,
    /// comma-separated), or a tmux config read past the ones that work
    /// (`VOICEMUX_UI_TEST_TMUX_CONFIG_READS_THAT_WORK`).
    mutating func refuses(_ text: String) -> Bool {
        if let name = text.split(separator: " ").first, failingCommands.contains(String(name)) { return true }
        guard var reads = configReads, text == TmuxConfigMonitor.readCommand else { return false }
        reads.done += 1
        configReads = reads
        return reads.done > reads.work
    }
}
#endif
