#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import SwiftUI

/// Mirrors the scripted agent transport's call log so a UI test can read it.
@MainActor final class AgentDebugProbeModel: ObservableObject {
    static let shared = AgentDebugProbeModel()

    /// The probe exists only when a UI test replays an agent script.
    static var isActive: Bool { isActive(in: ProcessInfo.processInfo.environment) }

    /// Whether `environment` turns the probe on.
    nonisolated static func isActive(in environment: [String: String]) -> Bool {
        environment["VOICEMUX_UI_TEST_AGENT_SCRIPT"]?.isEmpty == false
    }

    @Published private(set) var transportLog: [String] = []
    @Published private(set) var controlCalls: [String] = []
    private var transportGeneration = 0

    /// Clears the transport log for a new scripted transport and returns the token its log callbacks must pass.
    func beginTransport() -> Int {
        transportGeneration += 1
        transportLog = []
        return transportGeneration
    }

    /// Ignores logs from a transport that a newer one has replaced.
    func setTransportLog(_ log: [String], generation: Int) {
        guard generation == transportGeneration else { return }
        transportLog = log
    }

    func setControlCalls(_ calls: [String]) {
        controlCalls = calls
    }
}

/// A 1x1 pt transparent view, `agent.debug.transport`, whose accessibility value is the scripted transport's
/// log joined by newlines, plus `agent.debug.calls` for the recorded app-control calls. Neither takes touches.
struct AgentDebugProbeView: View {
    @ObservedObject private var model = AgentDebugProbeModel.shared

    var body: some View {
        HStack(spacing: 0) {
            probe("agent.debug.transport", model.transportLog)
            probe("agent.debug.calls", model.controlCalls)
        }
        .frame(width: 2, height: 1)
        .allowsHitTesting(false)
    }

    private func probe(_ identifier: String, _ lines: [String]) -> some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier(identifier)
            .accessibilityValue(lines.joined(separator: "\n"))
    }
}
#endif
