import SwiftUI

/// Logs, at info in the `ui` category, the app's screens and the sheets and covers over them as they come and
/// go, so an exported log says where the user was. Names only: never what a screen shows.
enum PresentationLog {
    static func screen(_ name: String) {
        VoiceMuxLog.info(.ui, "screen.shown", ["screen": name])
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        ScreenHistoryProbe.record(name)
#endif
    }

    /// A screen pushed over another, closing; the one under it is on show again.
    static func closed(_ name: String) {
        VoiceMuxLog.info(.ui, "screen.closed", ["screen": name])
    }

    static func presentation(_ name: String, isPresented: Bool) {
        if isPresented {
            VoiceMuxLog.info(.ui, "sheet.presented", ["sheet": name])
        } else {
            VoiceMuxLog.info(.ui, "sheet.dismissed", ["sheet": name])
        }
    }
}

extension View {
    /// Logs `name` presented or dismissed each time `isPresented` changes.
    func logsPresentation(_ name: String, isPresented: Bool) -> some View {
        onChange(of: isPresented) { _, presented in
            PresentationLog.presentation(name, isPresented: presented)
        }
    }

    /// Logs the screen `name` each time it changes, and the first one on appearing.
    func logsScreen(_ name: String) -> some View {
        onChange(of: name, initial: true) { _, screen in PresentationLog.screen(screen) }
    }
}
