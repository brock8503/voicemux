import SwiftUI
import UIKit

struct GhosttySurfaceScreenPresentation: Equatable {
    let workspaceID: SavedWorkspace.ID
    let sessionName: String
    let serverName: String
    let terminalTheme: TerminalTheme
    /// The toolbar's keys, aliases and shortcuts, resolved for the session's server.
    let toolbarItems: [InputSurfaceItem]
    /// The composer row's items, resolved as the toolbar's are; empty for none.
    let composerItems: [InputSurfaceItem]
    /// The session's server's tmux config, nil when it has none; for the shortcut palette's tmux collections.
    let tmuxConfig: TmuxSessionConfig?
    let loadingTitle: String
    /// The session's state as the root sees it, which says whether it is reconnecting.
    var runtimeState: TerminalRuntimeState = .connecting
    /// The terminal width setting, as a multiple of the screen's width (`TerminalSettings.terminalWidthFactor`).
    var terminalWidthFactor: CGFloat = 1
    /// A pinch resizes the terminal's text instead of zooming panes (`TerminalSettings.pinchResizesText`).
    var pinchResizesText = false
    /// The session's server is at an address iOS reaches only once Local Network is allowed (`LocalNetworkHost`);
    /// decided here, so no host reaches the view layer.
    var serverIsOnLocalNetwork = false
}

/// The `@voicemux-*` config of the server a session is on, with that server's ID.
struct TmuxSessionConfig: Equatable {
    let serverID: UUID
    let config: TmuxVoiceMuxConfig
}
