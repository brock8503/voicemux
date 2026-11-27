# voicemux-mcp

A small MCP server that lets the VoiceMux voice agent (ElevenLabs, running in the
cloud) work with this host's tmux sessions directly. It speaks MCP over
Streamable HTTP (stateless, JSON responses) on `http://127.0.0.1:7311/mcp`;
Tailscale Funnel provides the public HTTPS URL. It is not part of the iOS build.

## Tools

All tools are prefixed `host_` so the model never confuses them with the app's
client tools.

| Tool | Arguments | Returns |
| --- | --- | --- |
| `host_list_sessions` | none | `{ sessions: { name, windows, attached }[], note? }`; with no tmux server, `sessions` is `[]` and `note` says why |
| `host_capture_pane` | `target` (tmux target, `^[A-Za-z0-9_.:%$@-]{1,64}$`), `lines` (integer 1 to 2000, default 60) | `{ target, text, truncated }`; `text` is at most 4096 bytes, newest output kept |
| `host_send_keys` | `target`, `keys` (1 to 64 items, each at most 4096 characters) | `{ ok: true }` |
| `host_run` | `target`, `command` (one line, at most 4096 characters) | `{ target, text, truncated, timedOut }` |
| `host_new_window` | `session` (a session name or `$` id), `name` (optional, 1 to 64 characters, no `#`, no leading `-`) | `{ window }` as `session:index` |

Targets are matched exactly, never the way tmux's own `-t` would match them
(a unique prefix or pattern of a session name, or failing that a window name
in some other session). A target is a pane id (`%3`), a window id (`@2`, its
active pane), or `session[:window[.pane]]`: the session is its `$` id or its
whole name, the window its `@` id, its index or its whole name, and the pane
its index; a session or window alone means its active pane. Every tool lists
the panes (`list-panes -a`), picks the one exact match, and then addresses
tmux only by pane or session id. A target with no exact match is refused with
"No such target: <target>"; one that names two windows of the same name is
refused too.

The first two are read tools. **`host_send_keys`, `host_run` and
`host_new_window` are write tools: set each to require approval in the
ElevenLabs MCP server settings.**

- `host_send_keys` sends each item with its own `send-keys` call. An item that
  is a key name (`Enter`, `Escape`, `Tab`, `BSpace`, `Space`, `Up`, `Down`,
  `Left`, `Right`, `Home`, `End`, `PageUp`/`PPage`, `PageDown`/`NPage`,
  `C-a` to `C-z`, `M-<letter>`, `F1` to `F12`) is sent as that key; anything
  else is typed literally with `-l`. Literal text may not contain control
  characters (tabs and newlines included) or invisible formatting characters;
  send `Enter` or `Tab` items instead. A pane in copy mode is refused, since
  its keys would go to copy-mode bindings rather than the program. The app's
  approval card shows key items as `[Enter]` and text items quoted; it keeps
  its own copy of the key names, and both pass `test/key-name-vectors.json`.
- `host_run` only types into a pane whose shell is idle at a drawn prompt:
  the pane's command is a shell (`sh`, `bash`, `zsh`, `fish`, `dash`, `ksh`),
  the pane is not in copy mode, the pane's own process is a shell started
  interactive (not `sh -c '...'`, `bash -ic '...'` or `bash script.sh`, whose
  prompts belong to the script; any `-c`, even with `-i`, is a command
  string, and each shell's value-taking options are read from its own table,
  so `sh -C script` is a script while `fish -C 'set x 1'` is not; `sh`, which
  may be dash, bash, zsh or ksh, is refused with any option that takes a
  value, since those shells read `sh -ovi script` differently), the
  shell's standard input is the pane's terminal (not `sh < script` or a shell
  fed from a pipe, which draw prompts on the terminal but read commands
  elsewhere), the terminal's foreground process group is the shell's own
  pid, and no other process on the pane's terminal is in that group. One
  `ps -A -o pid=,pgid=,tpgid=,tty=,args=`, filtered by `#{pane_tty}`, shows
  all three. tmux names a pane after its foreground group's leader, so a job
  the shell started with job control is refused even though tmux names it
  `bash`; a shell without job control (a pane started as `sh -c '...'`, or
  after `set +m`) runs its programs in its own group, so they show up only as
  other members of it. The cursor must also be past column 0, and two reads
  150 ms apart must show the same cursor, history size and cursor line. It
  waits up to 5 seconds for that (a prompt's own `$(...)` runs in the shell's
  group while it draws), then refuses. It sends `C-u` (clearing
  anything half typed), types the command literally and presses Enter. The
  command counts as finished once the shell again owns the terminal, by the
  same test, at a settled prompt and either a job owned the terminal meanwhile or the screen
  has moved on from the typed line (builtins such as `cd` never hand the
  terminal over). It waits at most 60 seconds (then `timedOut` is true) and
  returns the last 60 lines, capped and redacted like `host_capture_pane`. At
  most 4 `host_run` calls run at once; more get "The host server is busy. Try
  again shortly." A client that disconnects cancels its wait.
- `host_new_window` runs `new-window -d -P -F '#{session_name}:#{window_index}'`;
  `-d` leaves attached clients on the window they are viewing.
- Each write tool resolves its target to a pane id first and holds that
  pane's lock for its whole run, so calls on one pane never interleave; calls
  on different panes run in parallel.

Limits of `host_run`, which judges a prompt only from tmux formats and `ps`:

- A pane whose own process is a wrapper (for example `script` or
  `reattach-to-user-namespace` running the shell) is refused, because the
  shell is not the pane's process and never matches the foreground group.
- A prompt that never settles is refused after 5 seconds: one that redraws
  itself (a clock, a spinner, an async git status), or one that leaves the
  cursor in column 0 (an empty last prompt line).
- Blocking builtins that leave the cursor past column 0 (`read -p`, `select`)
  look like a finished command, so `host_run` reports them done while the
  shell is still waiting for input.
- A slow `PROMPT_COMMAND` that runs an external program makes the shell the
  terminal's foreground group only intermittently, so the pane is refused
  immediately rather than waited for.
- A root process that forks the shell (a wrapper that starts it without
  `exec`) is always refused, because the pane's pid never owns the terminal.
- The standard input check reads `/proc/<pid>/fd/0` on Linux and runs
  `lsof -a -p <pid> -d 0` elsewhere (macOS ships `lsof`). Where neither works
  (no `/proc`, no `lsof`), every pane is refused. It is checked once, after
  the prompt settles and just before typing, so a shell that later runs
  `exec < file` is not caught until the next `host_run`.
- A command that only changes the screen back to exactly the same prompt line
  and position, without starting a job, is only detected at the 60 second
  timeout.

## Security

- Every request, on every path and method, must carry
  `Authorization: Bearer <VOICEMUX_MCP_TOKEN>`; anything else gets 401 and no
  tool list. The token is compared in constant time (HMAC digests, so its
  length does not leak either).
- The server refuses to start when `VOICEMUX_MCP_TOKEN` is unset or shorter than
  32 characters. Generate one with `openssl rand -hex 32`.
- It binds to `127.0.0.1` only.
- Requests that carry an `Origin` header are refused (403) unless the origin is
  listed in `VOICEMUX_MCP_ALLOWED_ORIGINS`, which protects against DNS rebinding
  from a browser. Server-to-server clients such as ElevenLabs send no `Origin`.
- tmux runs through `execFile("tmux", args)`, never a shell, and targets are
  validated before tmux runs. Keys, commands and window names are separate
  arguments (keys after `--`), so tmux never reads them as options and no
  shell interprets them on the way in.
- tmux formats: every `-F` format is a constant, targets cannot contain `#`,
  `{` or `(`, and `send-keys` text is not format expanded. Window names are
  (`new-window -n`), so they may not contain `#`; otherwise `#()` would run a
  shell job.
- Free text (literal keys, commands, window names) rejects Unicode control
  (Cc) and format (Cf) characters and U+2028/U+2029, so bidi overrides and
  zero-width characters cannot make an approval prompt show something other
  than what runs.
- Output passes through the same secret redaction as the app's
  `AgentSecretRedactor` (`src/redact.ts`). Both implementations must pass
  `test/redaction-vectors.json`; change patterns and vectors together.

## Environment

| Variable | Default | Meaning |
| --- | --- | --- |
| `VOICEMUX_MCP_TOKEN` | required | Bearer token, at least 32 characters |
| `VOICEMUX_MCP_PORT` | `7311` | Port on 127.0.0.1 |
| `VOICEMUX_MCP_ALLOWED_ORIGINS` | empty | Comma-separated browser origins to accept |

## Deploy

Replace `USERNAME`, `<node>` (absolute path of the `node` binary, from
`command -v node`), `<repo>` (this checkout) and `<token>` with your own values.

### Install

```sh
cd <repo>/tools/voicemux-mcp
npm ci && npm run build
```

`package-lock.json` targets `registry.npmjs.org`. A registry override in your
shell, such as `NPM_CONFIG_REGISTRY`, takes precedence over `.npmrc` and
redirects npm to another mirror; unset it (or set it to
`https://registry.npmjs.org/`) for `npm ci`, and make sure no other hostname
ends up in the lockfile.

### Token

```sh
openssl rand -base64 48
```

Any random string of 32 or more characters works. Keep it out of the plist,
the unit file and shell history; the sections below read it from the macOS
login keychain or from a `0600` file.

### macOS (launchd)

Store the token in the login keychain once:

```sh
security add-generic-password -a "$USER" -s voicemux-mcp -w
```

(`-w` last, with no value, prompts for it.) Then a small wrapper reads it and
`exec`s node, so launchd supervises node itself. Save it as
`~/bin/voicemux-mcp-run` and `chmod 700` it:

```sh
#!/bin/sh
VOICEMUX_MCP_TOKEN=$(security find-generic-password -a "$USER" -s voicemux-mcp -w) || exit 1
export VOICEMUX_MCP_TOKEN
exec <node> <repo>/tools/voicemux-mcp/dist/main.js
```

A LaunchAgent runs in the login session, which has the keychain unlocked, and
reaches the login user's tmux server on the default socket
(`$TMUX_TMPDIR/tmux-<uid>/default`, falling back to `/tmp`). The server does
not support `-L` or `-S` named sockets in production. If your tmux sessions
use a custom `TMUX_TMPDIR`, add it to the plist's `EnvironmentVariables`
(see the snippet after the plist), or the server will report no tmux server.
Save it as `~/Library/LaunchAgents/dev.voicemux.mcp.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>dev.voicemux.mcp</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Users/USERNAME/bin/voicemux-mcp-run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>/Users/USERNAME/Library/Logs/voicemux-mcp.log</string>
  <key>StandardErrorPath</key>
  <string>/Users/USERNAME/Library/Logs/voicemux-mcp.log</string>
</dict>
</plist>
```

Add these two lines inside `EnvironmentVariables` only if you use a custom
`TMUX_TMPDIR`:

```xml
    <key>TMUX_TMPDIR</key>
    <string>/path/to/tmux-tmpdir</string>
```

`PATH` must include the directory holding `tmux`. Load and check it:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.voicemux.mcp.plist
launchctl print gui/$(id -u)/dev.voicemux.mcp | head
tail ~/Library/Logs/voicemux-mcp.log
```

To avoid the keychain, replace the `VOICEMUX_MCP_TOKEN=` and `export` lines of
the wrapper with
`set -a; . ~/.config/voicemux-mcp/env; set +a`, where that file contains
`VOICEMUX_MCP_TOKEN=<token>` and is mode `0600`.

### Linux (systemd --user)

Create `~/.config/voicemux-mcp/env` with `chmod 600`, containing one line:

```
VOICEMUX_MCP_TOKEN=<token>
```

Save `~/.config/systemd/user/voicemux-mcp.service`:

```ini
[Unit]
Description=voicemux-mcp host MCP server
After=network.target

[Service]
EnvironmentFile=%h/.config/voicemux-mcp/env
ExecStart=<node> <repo>/tools/voicemux-mcp/dist/main.js
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now voicemux-mcp.service
loginctl enable-linger "$USER"   # keep it running while logged out
journalctl --user -u voicemux-mcp.service -e
```

The service must run as the user who owns the tmux server, on the default
socket (`-L` and `-S` named sockets are not supported in production). If your
tmux sessions use a custom `TMUX_TMPDIR`, add `Environment=TMUX_TMPDIR=/path/to/tmux-tmpdir`
to the `[Service]` section (or add the line to the env file), or the server will
report no tmux server.

### Expose it with Tailscale Funnel

```sh
tailscale funnel --bg 7311
tailscale funnel status    # shows the public https://<host>.<tailnet>.ts.net URL
```

Without `--bg`, `tailscale funnel 7311` runs in the foreground and stops when
the terminal closes; `--bg` keeps the configuration running in the background.
To turn it off, run `tailscale funnel --bg 7311 off` or `tailscale funnel reset`;
the exact off syntax depends on the Tailscale version, so check
`tailscale funnel --help`.

**Funnel makes the server reachable from the whole internet.** The bearer
token is the only gate, and the tools type into your terminals, so treat the
token like an SSH key. ElevenLabs calls from its cloud and needs a public URL,
so Funnel is required for the voice agent. If the caller can reach your
tailnet (your own scripts or a client on a tailnet device), prefer
`tailscale serve --bg 7311`, which keeps the server private to the tailnet.

Check from outside the tailnet (for example a phone on cellular):

```sh
curl -i https://<host>.<tailnet>.ts.net/mcp                      # expect 401
curl -i -H "Authorization: Bearer <token>" https://<host>.<tailnet>.ts.net/mcp
```

### Register with the ElevenLabs agent

In the agent's tools, add a custom MCP server:

- Server URL: `https://<host>.<tailnet>.ts.net/mcp` (it must end in `/mcp`).
- Secret header: name `Authorization`, value `Bearer <token>`, stored as a
  secret.
- Tool approval mode: **require approval** for `host_send_keys`, `host_run`
  and `host_new_window`; no approval for `host_list_sessions` and
  `host_capture_pane`.
- Tool response timeout: set it above 60 seconds (for example 90), because
  `host_run` can wait up to 60 seconds for a command to finish.

In the VoiceMux app, open Settings and fill in "Host server name" with the name
the agent shows for this server (for example `mac-mini`), so approval cards
read "on mac-mini via host server".

### Rotate the token

1. Generate a new token (`openssl rand -base64 48`).
2. Update the keychain item (`security add-generic-password -U -a "$USER" -s
   voicemux-mcp -w`) or the `0600` env file.
3. Restart: `launchctl kickstart -k gui/$(id -u)/dev.voicemux.mcp`, or
   `systemctl --user restart voicemux-mcp.service`.
4. Update the ElevenLabs secret header to `Bearer <new token>`.
5. Confirm the old token now gets 401 and the new one works. If the old token
   leaked, run `tailscale funnel reset` until step 4 is done.

## Develop

Requires Node 22.12 or later.

```sh
npm ci
npm test          # vitest
VOICEMUX_MCP_INTEGRATION=1 npm test   # also drives a real tmux on its own socket (-L voicemux-mcp-test)
npm run typecheck
npm run build     # emits dist/
VOICEMUX_MCP_TOKEN=$(openssl rand -hex 32) npm start
```
