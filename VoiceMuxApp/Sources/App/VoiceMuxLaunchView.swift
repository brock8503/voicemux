import SwiftUI

/// What launch shows while the library loads (Q9, user 2026-12-18). A launch that will reopen the last terminal looks
/// like that terminal opening from its first frame, with the terminal's own "Opening session" on its background;
/// any other launch shows "Loading VoiceMux".
enum LaunchLook: Equatable {
    case loading
    case openingSession(TerminalTheme)

    init(kept: LastTerminal?) {
        guard let kept else {
            self = .loading
            return
        }
        self = .openingSession(kept.theme ?? TerminalSettings.default.theme)
    }
}

struct VoiceMuxLaunchView: View {
    let look: LaunchLook

    var body: some View {
        content.logsScreen(screenName)
    }

    private var screenName: String {
        switch look {
        case .loading: "launch.loading"
        case .openingSession: "launch.opening-session"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch look {
        case .loading:
            ProgressView("Loading VoiceMux")

        case .openingSession(let theme):
            ZStack {
                theme.terminalSurfaceBackground.ignoresSafeArea()
                GeometryReader { proxy in
                    openingSession
                        // Where the terminal's own sits: it is laid out above the toolbar row, so the words don't
                        // move as the terminal takes over.
                        .padding(.bottom, GhosttyTerminalCoverModel.toolbarChromeHeight(
                            GhosttyPhoneChromeLayout(screenSize: proxy.size)
                        ))
                }
            }
            .voicemuxAppTheme(theme)
        }
    }

    /// The terminal's own overlay as it shows while a session starts; it takes no taps.
    private var openingSession: some View {
        GhosttySurfaceStatusOverlay(
            projection: .starting,
            loadingTitle: TerminalRuntimeStatusPresentation.defaultLoadingTitle,
            sessionName: "",
            serverName: "",
            onReconnect: {},
            onCloseSession: {},
            onRestartSession: {},
            onUpdateCredentials: {},
            onEditServer: {},
            onCancel: {},
            onTrustHostKey: {}
        )
    }
}
