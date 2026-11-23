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

Both are read tools. Write tools arrive in a later change and must be set to
require approval in the ElevenLabs MCP server settings.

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
  validated before tmux runs.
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
npm run typecheck
npm run build     # emits dist/
REMUX_MCP_TOKEN=$(openssl rand -hex 32) npm start
```
