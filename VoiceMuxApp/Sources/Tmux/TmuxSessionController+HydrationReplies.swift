import Foundation

extension TmuxSessionController {
    /// Logs each pane's hydration as tmux answered it: the size of every capture, the pending output fed to the pane
    /// after them, the pane's output while they were out, and the first output after them. Sizes and counts only,
    /// so a pane that shows old text after a reconnect says which of them brought it.
    func logHydrationReplies(in data: Data) {
        let measured = hydrationReplies.scan(data, at: .now)
        for report in measured.reports {
            VoiceMuxLog.info(.tmux, "hydration.replies", [
                "pane": report.pane.rawValue,
                "history_bytes": report.historyBytes, "history_lines": report.historyLines,
                "saved_bytes": report.savedScreenBytes,
                "screen_bytes": report.screenBytes, "screen_lines": report.screenLines,
                "pending_bytes": report.pendingBytes,
                "output_lines": report.outputLines, "output_bytes": report.outputBytes,
                "span_ms": report.spanMilliseconds
            ])
        }
        for first in measured.firstOutputs {
            VoiceMuxLog.info(.tmux, "hydration.firstOutput", [
                "pane": first.pane.rawValue, "bytes": first.bytes, "after_ms": first.afterMilliseconds
            ])
        }
    }
}
