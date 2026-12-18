import GhosttyKit
import SwiftUI

enum GhosttyKitBuildModePolicy {
    static func releaseValidationFailure(for mode: ghostty_build_mode_e) -> String? {
        guard mode != GHOSTTY_BUILD_MODE_RELEASE_FAST else { return nil }

        return "VoiceMux Release requires ReleaseFast GhosttyKit; detected \(name(for: mode)). Run scripts/build_release_ghosttykit.sh and rebuild."
    }

    private static func name(for mode: ghostty_build_mode_e) -> String {
        switch mode {
        case GHOSTTY_BUILD_MODE_DEBUG:
            "Debug"
        case GHOSTTY_BUILD_MODE_RELEASE_SAFE:
            "ReleaseSafe"
        case GHOSTTY_BUILD_MODE_RELEASE_FAST:
            "ReleaseFast"
        case GHOSTTY_BUILD_MODE_RELEASE_SMALL:
            "ReleaseSmall"
        default:
            "unknown (\(mode.rawValue))"
        }
    }
}

@main
struct VoiceMuxApp: App {
    init() {
        VoiceMuxLaunchHeader.current.log()
        // Shake opens the report in these builds, so iOS's shake to undo (its "Undo Typing" alert) must not compete
        // with it. App Store builds keep the default.
        if FeedbackReportAvailability.current {
            // Also once launching finishes: setting it only in init did not hold (the hosted unit test still read true).
            let turnOff = { UIApplication.shared.applicationSupportsShakeToEdit = false }
            turnOff()
            NotificationCenter.default.addObserver(
                forName: UIApplication.didFinishLaunchingNotification, object: nil, queue: .main
            ) { _ in turnOff() }
        }
        VoiceMuxMetricKitSubscriber.shared.start()
        VoiceMuxSystemConditionLog.shared.start()
        // From launch, so a terminal screen can read back where the keyboard is after a time it didn't listen, and
        // a pane's slide can follow a keyboard move that began before the pane heard of it.
        _ = GhosttyKeyboardFrameTracker.shared
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: nil
        ) { _ in VoiceMuxLog.flush() }
        VoiceMuxReconnectLog.shared.record("launch")
        VoiceMuxFontScale.shared.followBoldText()
        VoiceMuxFontAppearance.apply()
        GhosttyKeyboardWindowTracker.shared.start()
        #if DEBUG
        MainThreadStallWatch.startForUITests()
        FeedbackShakeDebugHook.start()
        VoiceMuxContrast.followUITestOverride()
        #endif
        #if !DEBUG
        if let failure = GhosttyKitBuildModePolicy.releaseValidationFailure(
            for: ghostty_info().build_mode
        ) {
            fatalError(failure)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let gallery = SetupPreviewGallery.requested {
                gallery
            } else {
                RootView()
            }
            #else
            RootView()
            #endif
        }
    }
}
