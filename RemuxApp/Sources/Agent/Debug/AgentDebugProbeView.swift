#if DEBUG || REMUX_LIVE_UI_TESTING
import SwiftUI

/// Mirrors the scripted agent transport's call log so a UI test can read it.
@MainActor final class AgentDebugProbeModel: ObservableObject {
    static let shared = AgentDebugProbeModel()

    /// The probe exists only when a UI test replays an agent script.
    static var isActive: Bool {
        ProcessInfo.processInfo.environment["REMUX_UI_TEST_AGENT_SCRIPT"]?.isEmpty == false
    }

    @Published var transportLog: [String] = []
}

/// A 1x1 pt transparent view, `agent.debug.transport`, whose accessibility value is the scripted transport's
/// log joined by newlines. It never takes touches.
struct AgentDebugProbeView: View {
    @ObservedObject private var model = AgentDebugProbeModel.shared

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier("agent.debug.transport")
            .accessibilityValue(model.transportLog.joined(separator: "\n"))
    }
}
#endif
