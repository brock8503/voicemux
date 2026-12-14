#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import SwiftUI

/// The screens shown since launch, in order, as `PresentationLog` logs them, for a UI test to read: one that must not
/// see Home for even a frame can't catch it by polling, because a launch waits for the app to settle first.
/// Active when the launch environment sets `VOICEMUX_UI_TEST_SCREEN_HISTORY=1`.
@MainActor
final class ScreenHistoryProbe: ObservableObject {
    static let shared = ScreenHistoryProbe()
    nonisolated static let isActive = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SCREEN_HISTORY"] == "1"

    @Published private(set) var screens: [String] = []

    nonisolated static func record(_ screen: String) {
        guard isActive else { return }
        Task { @MainActor in shared.screens.append(screen) }
    }
}

struct ScreenHistoryProbeView: View {
    @ObservedObject private var probe = ScreenHistoryProbe.shared

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityIdentifier("debug.screen-history")
            .accessibilityValue(probe.screens.joined(separator: ","))
    }
}
#endif
