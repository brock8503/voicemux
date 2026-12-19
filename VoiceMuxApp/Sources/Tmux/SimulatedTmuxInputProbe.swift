#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import SwiftUI

/// What the simulated tmux server has been sent for its panes, so a UI test can read what a key or an alias
/// sent. On with `VOICEMUX_UI_TEST_TMUX_INPUT_PROBE=1`.
@MainActor final class SimulatedTmuxInputProbe: ObservableObject {
    static let shared = SimulatedTmuxInputProbe()

    static var isActive: Bool {
        VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] == "1"
    }

    @Published private(set) var received = Data()

    /// Empties what was received, for an in-process test's new launch.
    func resetForInProcessTests() { received = Data() }

    func append(_ input: Data) {
        guard Self.isActive else { return }
        received.append(input)
    }

    /// `input` as text, its control characters escaped: `\r`, `\n`, `\t`, `\e` for Escape, `\xNN` for the rest.
    nonisolated static func describe(_ input: Data) -> String {
        String(decoding: input, as: UTF8.self).unicodeScalars.map { scalar in
            switch scalar {
            case "\r": #"\r"#
            case "\n": #"\n"#
            case "\t": #"\t"#
            case "\u{1B}": #"\e"#
            case "\\": #"\\"#
            default:
                scalar.value < 0x20 || scalar.value == 0x7F
                    ? String(format: #"\x%02x"#, scalar.value)
                    : String(scalar)
            }
        }.joined()
    }
}

/// A 1x1 pt transparent view, `simulated-tmux.received-input`, whose accessibility value is what the simulated
/// server's panes were sent, escaped as `SimulatedTmuxInputProbe.describe` does. It takes no touches.
struct SimulatedTmuxInputProbeView: View {
    @ObservedObject private var probe = SimulatedTmuxInputProbe.shared

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier("simulated-tmux.received-input")
            .accessibilityValue(SimulatedTmuxInputProbe.describe(probe.received))
    }
}
#endif
