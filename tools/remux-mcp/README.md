# remux-mcp

A small MCP server that lets the Remux voice agent (ElevenLabs, running in the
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
| `host_new_window` | `session` (tmux target), `name` (optional, 1 to 64 characters, no leading `-`) | `{ window }` as `session:index` |

The first two are read tools. **`host_send_keys`, `host_run` and
`host_new_window` are write tools: set each to require approval in the
ElevenLabs MCP server settings.**

- `host_send_keys` sends each item with its own `send-keys` call. An item that
  is a key name (`Enter`, `Escape`, `Tab`, `BSpace`, `Space`, `Up`, `Down`,
  `Left`, `Right`, `Home`, `End`, `PageUp`/`PPage`, `PageDown`/`NPage`,
  `C-a` to `C-z`, `M-<letter>`, `F1` to `F12`) is sent as that key; anything
  else is typed literally with `-l`. Literal text may not contain control
  characters (tabs and newlines included) or invisible formatting characters;
  send `Enter` or `Tab` items instead.
- `host_run` only types into a pane whose shell is idle at a drawn prompt:
  the pane's command is a shell (`sh`, `bash`, `zsh`, `fish`, `dash`, `ksh`),
  the pane is not in copy mode, the terminal's foreground process group is
  the shell's own pid (`ps -o tpgid= -p <pane_pid>`, so a running script is
  refused even though tmux names it `bash`), the cursor is past column 0, and
  two reads 150 ms apart show the same cursor, history size and cursor line.
  It waits up to 5 seconds for that, then refuses. It sends `C-u` (clearing
  anything half typed), types the command literally and presses Enter. The
  command counts as finished once the shell again owns the terminal at a
  settled prompt and either a job owned the terminal meanwhile or the screen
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
- A command that only changes the screen back to exactly the same prompt line
  and position, without starting a job, is only detected at the 60 second
  timeout.

## Security

- Every request, on every path and method, must carry
  `Authorization: Bearer <REMUX_MCP_TOKEN>`; anything else gets 401 and no
  tool list. The token is compared in constant time (HMAC digests, so its
  length does not leak either).
- The server refuses to start when `REMUX_MCP_TOKEN` is unset or shorter than
  32 characters. Generate one with `openssl rand -hex 32`.
- It binds to `127.0.0.1` only.
- Requests that carry an `Origin` header are refused (403) unless the origin is
  listed in `REMUX_MCP_ALLOWED_ORIGINS`, which protects against DNS rebinding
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
| `REMUX_MCP_TOKEN` | required | Bearer token, at least 32 characters |
| `REMUX_MCP_PORT` | `7311` | Port on 127.0.0.1 |
| `REMUX_MCP_ALLOWED_ORIGINS` | empty | Comma-separated browser origins to accept |

## Develop

Requires Node 22 or later.

```sh
npm ci
npm test          # vitest
REMUX_MCP_INTEGRATION=1 npm test   # also drives a real tmux on its own socket (-L remux-mcp-test)
npm run typecheck
npm run build     # emits dist/
REMUX_MCP_TOKEN=$(openssl rand -hex 32) npm start
```
