import SwiftUI
import UIKit

#if DEBUG
/// DEBUG probe, on under VOICEMUX_UI_TESTING or VOICEMUX_TRACE_COMPOSER_PERF:
/// counts body evaluations of the selected terminal screen and the
/// main-thread time of each composer-driven update pass, from invalidation to
/// the end of that run-loop iteration.
@MainActor
enum GhosttySurfaceScreenPerfProbe {
    static let isEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" ||
        VoiceMuxProcessEnvironment.current["VOICEMUX_TRACE_COMPOSER_PERF"] == "1"

    private(set) static var bodyEvalCount: UInt64 = 0
    private(set) static var barEvalCount: UInt64 = 0
    private(set) static var updatePassCount: UInt64 = 0
    private(set) static var updatePassTotalNanos: UInt64 = 0
    private static var pendingPass: (startedAt: UInt64, evalsAtStart: UInt64)?

    static func recordBodyEval() {
        guard isEnabled else { return }
        bodyEvalCount &+= 1
    }

    static func recordBarEval() {
        guard isEnabled else { return }
        barEvalCount &+= 1
    }

    static func beginComposerUpdatePassIfNeeded() {
        guard isEnabled, pendingPass == nil else { return }
        pendingPass = (GhosttyRuntimeTrace.nowNanos(), bodyEvalCount)
        DispatchQueue.main.async {
            finishComposerUpdatePass()
        }
    }

    private static func finishComposerUpdatePass() {
        guard let pass = pendingPass else { return }
        pendingPass = nil
        let elapsedNanos = GhosttyRuntimeTrace.nowNanos() - pass.startedAt
        updatePassCount &+= 1
        updatePassTotalNanos &+= elapsedNanos
        GhosttyRuntimeTrace.composerUpdatePass(evals: bodyEvalCount - pass.evalsAtStart, startedAt: pass.startedAt)
    }

    static var markerValue: String {
        let totalMs = Double(updatePassTotalNanos) / 1_000_000
        return "evals=\(bodyEvalCount);barEvals=\(barEvalCount);"
            + "passes=\(updatePassCount);"
            + "passMs=\(String(format: "%.3f", totalMs))"
    }
}

struct GhosttySurfaceScreenBodyEvalMarker: View {
    let value: String

    var body: some View {
        Color.clear
            .accessibilityElement()
            .accessibilityLabel("Body eval probe")
            .accessibilityValue(value)
            .accessibilityIdentifier("terminal.perf.bodyEvals")
    }
}
#endif
