import Foundation
import GhosttyKit

extension TerminalPaneRenderer {
    /// What a renderer draws with: the app, the surface config it starts from, the pane's display metrics and
    /// the theme.
    struct Setup {
        let app: ghostty_app_t
        let baseConfig: ghostty_terminal_surface_config_s
        let metrics: GhosttySurfaceDisplayMetrics
        let theme: TerminalTheme
    }

    /// What a renderer draws: the retained terminal, the fence that registers its native surface, where its
    /// input goes (nil for none), and the name its diagnostics use.
    struct Source {
        let terminal: any RetainedGhosttyTerminal
        let fence: any TerminalPaneRendererFence
        let writeInput: InputWriter?
        let diagnosticName: String
    }
}
