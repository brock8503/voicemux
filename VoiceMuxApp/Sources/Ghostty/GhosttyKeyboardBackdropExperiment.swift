import CoreGraphics
import Foundation

/// Settings' "Solid Backdrop Under Keyboard" experiment, off unless turned on. The terminal draws on behind the
/// keyboard, so tmux's rows stay put as it comes and goes; on a phone the translucent keyboard then blurs those
/// rows again on every frame of a scroll, and the scroll stutters. With this on, the screen covers the terminal
/// under the keyboard in its background colour, so the user can compare the two on the phone. Only the drawing is
/// covered: the rows, the overscan and the scroll stay as they are.
enum GhosttyKeyboardBackdropExperiment {
    static let defaultsKey = "terminal.keyboard.solidBackdrop"

    static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    static func set(_ on: Bool, in defaults: UserDefaults) {
        defaults.set(on, forKey: defaultsKey)
        VoiceMuxLog.info(.settings, "keyboardSolidBackdrop.changed", ["on": on])
    }

    /// How tall the cover is, up from the screen's bottom edge: the keyboard's overlap while the experiment is on
    /// and the screen is in front, nothing otherwise.
    static func coverHeight(isOn: Bool, isSelected: Bool, keyboardOverlap: CGFloat) -> CGFloat {
        guard isOn, isSelected, keyboardOverlap.isFinite else { return 0 }
        return max(0, keyboardOverlap)
    }

    /// UI tests find the cover by its identifier; anywhere else it is no element at all.
    static var exposesCoverForUITests: Bool {
        #if DEBUG
        VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1"
        #else
        false
        #endif
    }
}
