import Foundation
import GhosttyKit

@MainActor
final class GhosttyTerminalDebugLatencyProbeController {
    struct SubmissionResult: Equatable {
        let statusMessage: String?
        let didSubmit: Bool
    }

    typealias DelayScheduler = @MainActor (
        _ delayMilliseconds: Int64,
        _ onDelaySatisfied: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>

    private var probe: DebugLatencyProbeCommand?
    private var delaySatisfied = false
    private var delayTask: Task<Void, Never>?
    private var delayGeneration: UInt64 = 0
    private let delayScheduler: DelayScheduler

    init(
        probe: DebugLatencyProbeCommand?,
        delayScheduler: @escaping DelayScheduler = GhosttyTerminalDebugLatencyProbeController.defaultDelayScheduler
    ) {
        self.probe = probe
        self.delayScheduler = delayScheduler
    }

    @discardableResult
    func scheduleIfNeeded(
        readiness: TerminalReadinessSnapshot,
        onDelaySatisfied: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let probe else { return false }
        guard readiness.phase == .running else { return false }
        guard !delaySatisfied else { return false }
        guard delayTask == nil else { return false }

        let delay = probe.delayMilliseconds
        guard delay > 0 else {
            delaySatisfied = true
            return true
        }

        delayGeneration &+= 1
        let generation = delayGeneration
        delayTask = delayScheduler(delay) { [weak self] in
            self?.completeDelay(generation: generation, onDelaySatisfied: onDelaySatisfied)
        }
        return true
    }

    func submitIfReady(
        readiness: TerminalReadinessSnapshot,
        sendInput: @MainActor (String) -> FocusedTerminalInputSubmissionResult,
        split: @MainActor (ghostty_action_split_direction_e) -> GhosttyTerminalActionOutcome,
        newWindow: @MainActor () -> GhosttyTerminalActionOutcome
    ) -> SubmissionResult? {
        guard var probe else { return nil }
        guard delaySatisfied else { return nil }
        guard let submission = probe.nextSubmission(
            isInputAvailable: TerminalReadinessProjector.isInputAvailable(readiness)
        ) else {
            self.probe = probe
            return nil
        }

        let statusMessage: String?
        switch submission.action {
        case .input, .keyEcho:
            guard let marker = submission.marker, let text = submission.text else {
                self.probe = probe
                return nil
            }
            statusMessage = Self.submitText(
                submission.action, marker: marker, text: text, probe: &probe, sendInput: sendInput
            )
        case .splitRight, .splitDown, .newWindow:
            Self.submitLayout(submission.action, probe: &probe, split: split, newWindow: newWindow)
            statusMessage = nil
        }

        self.probe = probe
        return SubmissionResult(statusMessage: statusMessage, didSubmit: true)
    }

    /// Types an input or key echo probe's marker, and for a key echo clears it with Control-U once accepted. The
    /// status to show, or nil when the terminal refused the marker and the probe is re-armed.
    private static func submitText(
        _ action: DebugLatencyProbeCommand.Action, marker: String, text: String,
        probe: inout DebugLatencyProbeCommand, sendInput: @MainActor (String) -> FocusedTerminalInputSubmissionResult
    ) -> String? {
        let isKeyEcho = action == .keyEcho
        GhosttyRuntimeTrace.registerLatencyProbe(
            marker: marker,
            label: isKeyEcho ? "debug-key-echo" : "debug-input",
            submittedAt: GhosttyRuntimeTrace.nowNanos()
        )
        let bytes = text.lengthOfBytes(using: .utf8)
        GhosttyRuntimeTrace.latencyMilestone(
            isKeyEcho
                ? "debugLatencyProbe.keyEcho submit marker=\(marker) characters=\(text.count) bytes=\(bytes)"
                : "debugLatencyProbe.input submit marker=\(marker) bytes=\(bytes)"
        )
        guard sendInput(text).isAccepted else {
            probe.markRejected()
            return nil
        }
        guard isKeyEcho else { return "debug latency input probe sent" }
        _ = sendInput("\u{15}")
        return "debug latency key echo probe sent"
    }

    /// Splits the pane or opens a window, re-arming the probe when the action isn't queued.
    private static func submitLayout(
        _ action: DebugLatencyProbeCommand.Action, probe: inout DebugLatencyProbeCommand,
        split: @MainActor (ghostty_action_split_direction_e) -> GhosttyTerminalActionOutcome,
        newWindow: @MainActor () -> GhosttyTerminalActionOutcome
    ) {
        let outcome: GhosttyTerminalActionOutcome
        switch action {
        case .splitRight:
            GhosttyRuntimeTrace.latencyMilestone("debugLatencyProbe.splitRight submit")
            outcome = split(GHOSTTY_SPLIT_DIRECTION_RIGHT)
        case .splitDown:
            GhosttyRuntimeTrace.latencyMilestone("debugLatencyProbe.splitDown submit")
            outcome = split(GHOSTTY_SPLIT_DIRECTION_DOWN)
        case .newWindow:
            GhosttyRuntimeTrace.latencyMilestone("debugLatencyProbe.newWindow submit")
            outcome = newWindow()
        case .input, .keyEcho:
            return
        }
        if !outcome.isQueued { probe.markRejected() }
    }

    func cancel() {
        delayGeneration &+= 1
        delayTask?.cancel()
        delayTask = nil
        delaySatisfied = false
    }

    private func completeDelay(
        generation: UInt64,
        onDelaySatisfied: @escaping @MainActor () -> Void
    ) {
        guard generation == delayGeneration else { return }
        delaySatisfied = true
        delayTask = nil
        onDelaySatisfied()
    }

    private static func defaultDelayScheduler(
        delayMilliseconds: Int64,
        onDelaySatisfied: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            guard !Task.isCancelled else { return }
            onDelaySatisfied()
        }
    }
}

struct DebugLatencyProbeCommand: Equatable {
    enum Action: String, Equatable {
        case input
        case keyEcho
        case splitRight
        case splitDown
        case newWindow
    }

    struct Submission: Equatable {
        let action: Action
        let marker: String?
        let text: String?
    }

    private static let environmentKey = "VOICEMUX_DEBUG_LATENCY_PROBE"
    private static let delayEnvironmentKey = "VOICEMUX_DEBUG_LATENCY_PROBE_DELAY_MS"

    private let action: Action
    private let probeID: String
    let delayMilliseconds: Int64
    private var didSubmit = false

    init(
        action: Action = .input,
        probeID: String = UUID().uuidString,
        delayMilliseconds: Int64 = 0
    ) {
        self.action = action
        self.probeID = Self.normalizedProbeID(probeID)
        self.delayMilliseconds = max(delayMilliseconds, 0)
    }

    init?(
        _ rawValue: String?,
        probeID: String = UUID().uuidString,
        delayMilliseconds: Int64 = 0
    ) {
        guard let rawValue, !rawValue.isEmpty else { return nil }

        let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "1", "true", "input":
            self.init(action: .input, probeID: probeID, delayMilliseconds: delayMilliseconds)
        case "key-echo", "key_echo", "key", "echo":
            self.init(action: .keyEcho, probeID: probeID, delayMilliseconds: delayMilliseconds)
        case "split-right", "split_right", "right":
            self.init(action: .splitRight, probeID: probeID, delayMilliseconds: delayMilliseconds)
        case "split-down", "split_down", "down":
            self.init(action: .splitDown, probeID: probeID, delayMilliseconds: delayMilliseconds)
        case "new-window", "new_window", "window":
            self.init(action: .newWindow, probeID: probeID, delayMilliseconds: delayMilliseconds)
        default:
            return nil
        }
    }

    static func fromEnvironment(
        _ environment: [String: String] = VoiceMuxProcessEnvironment.current
    ) -> DebugLatencyProbeCommand? {
#if DEBUG
        DebugLatencyProbeCommand(
            environment[environmentKey],
            delayMilliseconds: Self.delayMilliseconds(from: environment)
        )
#else
        _ = environment
        return nil
#endif
    }

    mutating func nextSubmission(
        isInputAvailable: Bool
    ) -> Submission? {
        guard !didSubmit, isInputAvailable else { return nil }

        didSubmit = true
        switch action {
        case .input:
            return Submission(
                action: action,
                marker: outputMarker,
                text: inputText
            )
        case .keyEcho:
            return Submission(
                action: action,
                marker: keyEchoMarker,
                text: keyEchoMarker
            )
        case .splitRight, .splitDown, .newWindow:
            return Submission(
                action: action,
                marker: nil,
                text: nil
            )
        }
    }

    mutating func markRejected() {
        didSubmit = false
    }

    var outputMarker: String {
        "__VOICEMUX_LATENCY_\(probeID)__"
    }

    var keyEchoMarker: String {
        String(UnicodeScalar(0x00A7)!)
    }

    var inputText: String {
        "printf __VOICEMUX_%s__ LATENCY_\(probeID)\r"
    }

    private static func normalizedProbeID(_ value: String) -> String {
        let allowed = value.filter { character in
            character.isLetter || character.isNumber
        }
        return String(allowed.prefix(16)).isEmpty ? "probe" : String(allowed.prefix(16))
    }

    private static func delayMilliseconds(from environment: [String: String]) -> Int64 {
        guard let rawValue = environment[delayEnvironmentKey] else { return 0 }
        return Int64(rawValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
}
