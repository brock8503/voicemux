# Architecture

VoiceMux keeps the iOS app shell separate from the tmux transport and the
Ghostty terminal runtime.

SwiftUI owns presentation and user intent. The transport layer moves bytes.
Ghostty renders terminal surfaces. Persistence is hidden behind repository and
store interfaces.

## Main Types

- `VoiceMuxRootModel`: top-level app coordinator for the library, setup flow,
  terminal sessions, and settings.
- `ConnectionProfileRepository`: persisted saved servers and tmux workspaces.
- `SSHCredentialStore`: saved SSH credentials, backed by Keychain in live builds.
- `TrustedHostStore`: SSH host identity persistence and validation.
- `TerminalSettingsRepository`: persisted terminal appearance settings.
- `TmuxControlTransport`: byte-stream transport boundary for a bare `tmux -C`
  control-mode exec channel.
- `TmuxSessionController`: wrapper around Ghostty's tmux session API. Ghostty
  owns command generation, control-mode parsing, reconciliation, and pane
  projection.
- `TmuxScreenModel`: terminal screen coordinator that connects a target,
  transport, and Ghostty tmux session runtime.
- `GhosttyRuntimeSurfaceRegistry`: tracks runtime-created Ghostty surfaces and
  focused pane state.

## Runtime Flow

```text
Saved server + workspace
-> SessionTarget
-> TmuxScreenModel
-> TmuxSessionController
-> TmuxControlTransport
-> SSH exec channel running tmux -C
-> Ghostty tmux session callbacks
-> Ghostty pane projections
-> SwiftUI/UIKit shell
```

Transport code does not import UI concepts. Ghostty surface views do not read
repositories directly.

### Flow control

On tmux 3.2 or newer the client sends `refresh-client -f pause-after=2`, so
tmux pauses a busy pane instead of flooding the connection. On `%pause`, a
hidden pane stays paused and a backlog snapshot is kept; recapture jumps to the
present screen instead of replaying the backlog. tmux 3.1 still works without
it. The logic lives in the Ghostty fork's `src/remux/tmux`.

### SSH keepalive

A quiet connection is probed 10 seconds after its last inbound byte, and it is
declared dead about 20 seconds after silence. The reconnect source
`.keepaliveTimeout` is handled automatically. See
`VoiceMuxApp/Sources/SSH/VoiceMuxSSHKeepalive.swift`.

### Held input

While reconnecting, the last screen stays visible but faded, with a
"Reconnecting..." pill. Keys typed in that window are held rather than sent,
and Return is dropped. The last screen, the pill and the holding last until the
new screen has drawn its panes (the readiness check that ends "Opening
session"), not merely until it connects, so the opening status never shows
during a reconnect. The screen then tells the root model
(`handleReconnectedScreenDrawn`), which drops the last screen and puts the held
text into that session's composer with warning styling. It is never sent
automatically. See
`GhosttyHeldInputBuffer.swift` and `GhosttyReconnectCarryover.swift` under
`VoiceMuxApp/Sources/Ghostty/`.

The last screen is the previous terminal itself, not a picture of it. The old
runtime's connection is shut (`TmuxScreenModel.keepScreenForReconnect`) but its
pane surfaces and scrollback stay alive, so the faded terminal can still be
scrolled while reconnecting. Its panes stay visible to Ghostty after the
connection closes (`TmuxTerminalSession.keepPresentingForKeptScreen`), since
Ghostty draws nothing for a hidden surface and a scroll would not show; the
root tells the kept terminal when the app leaves and returns, so it draws only
in the foreground. When the new screen draws, each of its panes opens where
the user had scrolled the same tmux pane in the kept terminal
(`VoiceMuxRootModel.carryKeptScrollPositions`), counted in rows above the
bottom, since both terminals end at the same recent lines but the new one may
hold less history. A pane whose history is too short to reach that row opens at
the bottom, on live output, as does a pane that was at the bottom; a pane that
is gone has nothing to restore. The pane's history is already in place then,
since the control client hands a pane's terminal to the app only after its
history capture. When tmux later rehydrates a pane (after a resize its terminal
couldn't follow, a history capture too large to send, or a program leaving the
alternate screen at another size), the erase and replay would send a scrolled
viewport to the bottom, so the active pane opens again the same rows above the
bottom (`GhosttyManagedSurface.terminalDidChange`), unless input went to it
since the last change. It forwards no keys, mouse reports, or pane
selection. It is released when the new runtime connects, on a restart, when the
reconnect fails, or when the session closes. A retry that fails while the app
is in the background keeps it, since returning to the foreground retries again;
that holds for a server found unreachable too, which while suspended is usually
just the network. Each return to the foreground earns one foreground retry. A
retry still connecting when the app returns has no failure to report then, so
when it fails later it is given that foreground retry instead of settling.
Nor does the return itself settle it: a runtime that has not attached yet
reports no foreground disconnect, and a foreground disconnect report while the
session is reconnecting leaves it reconnecting with its last screen.

`VoiceMuxReconnectLog` keeps the last 100 reconnect events in memory, in
Release too, for Settings' "Copy reconnect log": launch, lifecycle phases,
runtime state reports and their outcome, reconnects started, the last-screen
decision and what was kept (live, snapshot, or nothing and why), and thaws with
their reason. It holds no terminal text, server names, hosts or failure
messages; sessions appear as the first eight characters of their ID.
A reconnect that follows another keeps the first terminal. With nothing on screen to keep, a snapshot is shown
instead. There is no memory cap.

### Prediction

Local echo prediction runs when round-trip time is above 30 ms, measured as the
median of the last 8 tracked send-keys. Guesses are underlined and expire after
2 x RTT + 50 ms with no echo, so passwords are never shown. There are no guesses
on the alternate screen or for pastes. The "Predict typing" setting is on by
default. See the fork's `src/remux/predict.zig` and
`VoiceMuxApp/Sources/Tmux/TmuxRttEstimator.swift`.

### Inline images

Kitty graphics from programs in a pane show inline. tmux forwards them wrapped in
passthrough (`ESC P tmux; ... ESC \`), and the client unwraps that before the
pane terminal sees it. Pane terminals are given pixel geometry so programs can
size images to cells. PNG payloads are decoded in the client, and each screen
(primary and alternate) of a pane terminal stores at most 64 MB of images, so a
pane can hold up to 128 MB. Tap an image to open it full screen,
where it zooms and pans and can be shared or saved with the system share sheet.
Images are lost on reconnect, because tmux's pane capture is text only.
tmux needs `set -g allow-passthrough on` for images to reach VoiceMux.

A bare Kitty graphics APC (`ESC _ G ... ESC \`) printed in a tmux pane is
interpreted by tmux as a title-setting sequence, so its payload becomes the pane
title shown in the breadcrumb. Tools that wrap the sequence for tmux
(`ESC P tmux; ... ESC \`) are unaffected.

### Rows under the bars

The terminal draws under the top bars (status bar and breadcrumb) and under the
toolbar. These rows are not part of tmux's grid, so tmux never sees them. The
terminal's top edge sits just below the breadcrumb, and panes on the window's
top edge draw extra rows above it, rounded up to whole rows
(`TerminalTopOverscan`, the fork's `set_top_overscan_rows`). The first rows of a
fresh or cleared screen stay in view, and history shows under the bars. Panes
on the bottom edge draw rows under the toolbar the same way
(`TerminalBottomOverscan`). Taps, selection, links and images in these rows hit
what is drawn there.

### tmux config

A server can set some of VoiceMux's settings with `@voicemux-*` tmux options
(the theme, font, font size, typing prediction, multipane zoom and the two
haptics switches). The flow for each session:

```text
attach (session ready)
-> TmuxConfigMonitor reads `show-options -g`, then again when `@voicemux-rev` changes
-> TmuxScreenModel.onTmuxOptions
-> VoiceMuxRootModel caches the options and parses them into tmuxConfigs[serverID]
-> TerminalSettingsResolver
-> that server's sessions (SessionTarget.terminalSettings and the runtime)
```

How it learns `@voicemux-rev` changed: after its first read the monitor sends
`refresh-client -B 'voicemux-rev::#{@voicemux-rev}'`. On tmux 3.2 and later,
tmux then pushes `%subscription-changed` with each new revision (the Ghostty
fork reports it as `GHOSTTY_TMUX_ACTION_SUBSCRIPTION_CHANGED`, which
TmuxSessionController passes on), the monitor reads again, and it doesn't poll.
tmux 3.1 refuses the subscription, and the monitor polls the revision every
15 s while the app is active. The subscription is the client's, so every attach
subscribes again and polls until it succeeds. It is sent after the first read,
once the client takes commands: tmux reports the value once when it subscribes,
and the client drops notifications while it is still attaching.

Precedence, per setting: this device's override, else the server's tmux
value, else the built-in default. `terminalSettings` on the root model is the
device layer; `overriddenKeys` lists the settings the device pins. An edit made
in VoiceMux pins the settings it changed. `effectiveTerminalSettings(serverID:)`
resolves a server's settings, and nil (the library) has no tmux layer.
`onScreenTerminalSettings` follows the session on screen; the window's theme,
the app's font and size, and the haptics follow it.

Settings shows one server's settings and tmux sources, from Home too: the
session on screen's server, else the one last on screen (`lastShownServerID`,
in memory), else the first in the library, among the servers whose config
applies and sets something (`tmuxInspectableServers`,
`defaultTmuxInspectedServerID`). With two or more, its header is a picker,
for that visit only. Edits there are still this device's overrides.

The last options read from each server are cached in
`tmux-config/<server-id>.json` (`TmuxConfigCacheStore`). The cache is applied
when the library loads and before a session opens, so the session starts with
the server's settings before its first read. The raw options are cached, so a
newer app parses them again.

A server can opt out (`SavedServer.usesTmuxConfig`). Then its monitor never
starts (switching it off stops reads and the subscription), its options are
dropped, its cache is deleted and its sessions fall back to the device and
built-in values. Connection settings, credentials, host trust, the tmux path,
the agent, URLs and font files never come from tmux.

Besides settings, the config can define what the user taps
(`TmuxVoiceMuxConfig`):

- aliases (`@voicemux-alias-<name>`): a label, an optional hint, and either
  `send=` steps (text and key tokens, run by `ShortcutExecutor.execute(steps:)`)
  or `insert=` text for the composer;
- menus (`@voicemux-menu-<name>`): a titled list of aliases behind one key
  (`InputSurfaceMenuButton`);
- toolbar and composer lists (`@voicemux-toolbar-<profile>`,
  `@voicemux-composer-<profile>`): keys, aliases and menus, per app;
- collections (`@voicemux-collection-<name>`): palette tabs of aliases.
  `StarterVisibility` hides the built-in starter shortcuts the user never
  touched when a server brings its own collections or turns them off.
  Favourite and hidden aliases are this device's, kept per server in the
  shortcut store as `"<serverID>:<alias name>"`; a hidden alias leaves the
  palette and the agent's `run_shortcut`, but not the toolbars, composer rows
  or menus, which name it explicitly.
- spelling words (`@voicemux-words`, and the file `@voicemux-words-file`
  names, read over SFTP up to 64 KB on each live read): words the composers'
  spell checker should know. `TmuxComposerWords` gives them, with the
  server's alias and collection names, to `ComposerVocabulary`, and drops a
  server's when its config goes. The words are never logged, only counts.

`InputSurfaceResolver.items(kind:profile:...)` decides what the toolbar and
the composer row show for the focused pane: the app's tmux list, else tmux's
`default` list, else this device's base list (when tmux sets no list of that
kind); then this device's additions for that app (or `default`'s), then the
additions for every app (`"*"`). Items run through `InputSurfaceItemRunner`.
Settings' Toolbar & Composer screen shows the tmux items read-only and edits
only the device's lists and additions. `TmuxAliasDetailView` shows an alias's
exact text, with hidden characters written out, wherever an alias is listed,
and the agent's approval card shows it too, so a label can't hide what an
alias sends.

The focused pane's app picks the profile. `TmuxPaneAppMonitor` subscribes to
`@voicemux-app-format` (default `#{pane_current_command}`) for every pane, and
only when a profile other than `default` matters (from tmux or this device's
additions). tmux 3.1, or a failed subscribe, falls back to polling the focused
pane while it is on screen. `TmuxSubscriptionRouter` hands each
`%subscription-changed` to the monitor that subscribed under that name.
Reloads, subscriptions, cache failures and config problems are logged in the
`settings` and `tmux` categories, without option values or alias text.

## Persistence

Live builds store app data under the app's application-support root:

- saved servers in JSON
- saved workspaces in JSON
- terminal settings in JSON
- each server's last-read `@voicemux-*` options in JSON
- SSH credentials (password or private key) in Keychain
- trusted host identities in the trusted-host store

UI tests use in-memory repositories and deterministic transports when possible.

## Transport

SSH is the implemented transport. Unsupported transports fail explicitly
instead of silently falling back to SSH.

Authentication is per-identity and supports password, private key, or
Tailscale SSH. Tailscale SSH offers SSH's `none` user-auth method and stores no
credential in Keychain. This path currently supports Tailscale SSH rules with
the `accept` action and browser reauthentication for `check` rules. For
`check`, VoiceMux validates the Tailscale verification URL from the SSH banner,
offers to open it in the user's browser, and keeps authentication pending while
the user completes verification. Background prewarming is disabled for this
authentication method so it cannot produce an unsolicited browser prompt.

WireGuard only supplies a network path. Ordinary SSH servers reached through
WireGuard still require whatever password or key authentication they normally
use.

The transport boundary is small: prepare/start, write outbound bytes, stream
inbound bytes, report liveness when available, and close. It deliberately does
not allocate a PTY or inject tmux commands. Client size, tmux command
semantics, control-mode parsing, reconciliation, and pane materialization stay
inside Ghostty's tmux session API; terminal rendering stays out of generic app
views.
