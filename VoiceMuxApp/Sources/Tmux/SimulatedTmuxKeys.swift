#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

/// The simulated server's key options and prefix table, as `show-options -gv` and `list-keys -T prefix` print them.
struct SimulatedTmuxKeys: Sendable {
    var options: [String: String]
    var prefixTable: String

    /// tmux 3.4's own, in part.
    static let defaults = SimulatedTmuxKeys(
        options: ["prefix": "C-b", "prefix2": "None", "repeat-time": "500"],
        prefixTable: """
        bind-key    -T prefix       C-b                    send-prefix
        bind-key    -T prefix       \\"                     split-window
        bind-key    -T prefix       %                      split-window -h
        bind-key    -T prefix       [                      copy-mode
        bind-key    -T prefix       c                      new-window
        bind-key    -T prefix       n                      next-window
        bind-key    -T prefix       p                      previous-window
        bind-key    -T prefix       z                      resize-pane -Z
        bind-key    -T prefix       d                      detach-client
        bind-key    -T prefix       :                      command-prompt
        bind-key    -T prefix       x                      confirm-before -p "kill-pane #P? (y/n)" kill-pane
        bind-key -r -T prefix       Up                     select-pane -U
        bind-key -r -T prefix       Down                   select-pane -D
        bind-key -r -T prefix       Left                   select-pane -L
        bind-key -r -T prefix       Right                  select-pane -R
        bind-key    -T prefix       MouseDown1Pane         select-pane

        """
    )

    /// A config with `set -g prefix C-a` and its own bindings.
    static let custom = SimulatedTmuxKeys(
        options: ["prefix": "C-a", "prefix2": "None", "repeat-time": "500"],
        prefixTable: """
        bind-key    -T prefix       C-a                    send-prefix
        bind-key    -T prefix       |                      split-window -h
        bind-key    -T prefix       c                      new-window
        bind-key -r -T prefix       h                      select-pane -L
        bind-key -r -T prefix       H                      resize-pane -L 5
        bind-key    -T prefix       d                      detach-client
        bind-key    -T prefix       [                      copy-mode
        bind-key    -T prefix       x                      confirm-before -p "kill-pane #P? (y/n)" kill-pane
        bind-key    -T prefix       S                      set-window-option synchronize-panes

        """
    )
}

extension SimulatedTmuxKeys {
    /// `custom` with `VOICEMUX_UI_TEST_TMUX_KEYS=custom`, else `defaults`; `VOICEMUX_UI_TEST_TMUX_REPEAT_TIME` sets
    /// `repeat-time` in milliseconds, as `set -g repeat-time` would.
    init(environment: [String: String]) {
        self = environment["VOICEMUX_UI_TEST_TMUX_KEYS"] == "custom" ? .custom : .defaults
        if let repeatTime = environment["VOICEMUX_UI_TEST_TMUX_REPEAT_TIME"] { options["repeat-time"] = repeatTime }
    }
}
#endif
