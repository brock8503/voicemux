import http from "node:http";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { AbortedError, delay, PaneLocks } from "./paneLock.js";
import { scrub } from "./redact.js";
import {
  capturePaneArgs,
  DEFAULT_CAPTURE_LINES,
  execPs,
  foregroundGroupArgs,
  isKeyName,
  LIST_SESSIONS_ARGS,
  MAX_CAPTURE_BYTES,
  MAX_CAPTURE_LINES,
  newWindowArgs,
  paneInfoArgs,
  parseForegroundGroup,
  parsePaneInfo,
  parseSessions,
  type PaneInfo,
  type ProcessExec,
  sendKeyArgs,
  sendTextArgs,
  shellName,
  TMUX_NOT_FOUND,
  trimCapture,
  type TmuxExec,
} from "./tmux.js";
import {
  assertUsableToken,
  bearerChecker,
  hasUnsafeCharacters,
  isValidWindowName,
  MAX_WINDOW_NAME_LENGTH,
  TARGET_PATTERN,
} from "./validate.js";

export interface CreateServerOptions {
  /** The bearer token every request must present; at least 32 characters. */
  token: string;
  tmux: TmuxExec;
  /** Browser origins allowed to call the server. A request with any other `Origin` is refused. */
  allowedOrigins?: string[];
  /** Runs `ps`, used to find a pane's foreground process group. Tests pass a fake. */
  ps?: ProcessExec;
  /** How `host_run` waits for its command to finish. Tests shorten it; production uses the defaults. */
  runWait?: RunWait;
}

export interface RunWait {
  /** Give up waiting (and report `timedOut`) after this long. */
  timeoutMs: number;
  /** Time between `pane_current_command` checks. */
  pollMs: number;
  /** Pause after Enter before the first check, so the shell has started the command. */
  settleMs: number;
}

export const DEFAULT_RUN_WAIT: RunWait = { timeoutMs: 60_000, pollMs: 250, settleMs: 250 };
export const MAX_KEYS = 64;
export const MAX_KEY_LENGTH = 4096;
export const MAX_COMMAND_LENGTH = 4096;
/** `host_run` calls in flight at once, server-wide, including those waiting for their pane. */
export const MAX_CONCURRENT_RUNS = 4;
export const BUSY_MESSAGE = "The host server is busy. Try again shortly.";

/** State every request's MCP server shares: one lock per pane and the count of runs in flight. */
interface HostState {
  tmux: TmuxExec;
  ps: ProcessExec;
  runWait: RunWait;
  locks: PaneLocks;
  activeRuns: number;
}

export const MCP_PATH = "/mcp";
const MAX_BODY_BYTES = 1024 * 1024;

const VERSION = "0.1.0";

const targetSchema = z.string().regex(TARGET_PATTERN, "Not a valid tmux target");

/** The HTTP server for the MCP endpoint. It does not listen; the caller binds it (to 127.0.0.1). */
export function createServer(opts: CreateServerOptions): http.Server {
  assertUsableToken(opts.token);
  const isAuthorized = bearerChecker(opts.token);
  const allowedOrigins = new Set(opts.allowedOrigins ?? []);
  const host: HostState = {
    tmux: opts.tmux,
    ps: opts.ps ?? execPs,
    runWait: opts.runWait ?? DEFAULT_RUN_WAIT,
    locks: new PaneLocks(),
    activeRuns: 0,
  };

  return http.createServer((req, res) => {
    // Auth comes first on every method and path, so nothing is revealed without the token.
    if (!isAuthorized(req.headers.authorization)) {
      return sendJSON(res, 401, { error: "unauthorized" }, { "WWW-Authenticate": "Bearer" });
    }
    // DNS rebinding: a browser page must not drive this server through a rebound name.
    const origin = req.headers.origin;
    if (origin !== undefined && !allowedOrigins.has(origin)) {
      return sendJSON(res, 403, { error: "origin not allowed" });
    }
    const path = requestPath(req.url);
    if (path === undefined) return sendJSON(res, 400, { error: "bad request" });
    if (path !== MCP_PATH) return sendJSON(res, 404, { error: "not found" });
    // Stateless: no sessions to resume (GET) or end (DELETE).
    if (req.method !== "POST") return sendJSON(res, 405, { error: "method not allowed" }, { Allow: "POST" });

    handleMCP(req, res, host).catch(() => {
      if (!res.headersSent) sendJSON(res, 500, rpcError(-32603, "Internal error"));
      else res.end();
    });
  });
}

async function handleMCP(
  req: http.IncomingMessage,
  res: http.ServerResponse,
  host: HostState,
): Promise<void> {
  // A declared length over the limit is refused before reading, so the client is not cut off mid-upload.
  if (Number(req.headers["content-length"] ?? 0) > MAX_BODY_BYTES) {
    req.resume();
    return sendJSON(res, 413, rpcError(-32600, "Request body too large"), { Connection: "close" });
  }
  const body = await readBody(req, MAX_BODY_BYTES);
  if (body === undefined) return sendJSON(res, 413, rpcError(-32600, "Request body too large"), { Connection: "close" });
  let parsed: unknown;
  try {
    parsed = JSON.parse(body);
  } catch {
    return sendJSON(res, 400, rpcError(-32700, "Parse error"));
  }
  // A fresh server and transport per request, as the SDK recommends for stateless servers.
  const server = buildMCPServer(host);
  const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  res.on("close", () => {
    void transport.close();
    void server.close();
  });
  await server.connect(transport);
  await transport.handleRequest(req, res, parsed);
}

function buildMCPServer(host: HostState): McpServer {
  const { tmux } = host;
  const server = new McpServer({ name: "remux-mcp", version: VERSION });

  server.registerTool(
    "host_list_sessions",
    {
      title: "List host tmux sessions",
      description: "Lists every tmux session on this host with its window count and whether a client is attached.",
      inputSchema: {},
      outputSchema: {
        sessions: z.array(z.object({ name: z.string(), windows: z.number().int(), attached: z.boolean() })),
        note: z.string().optional(),
      },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async () => {
      const { stdout, code } = await tmux(LIST_SESSIONS_ARGS);
      if (code !== 0) {
        const note =
          code === TMUX_NOT_FOUND ? "tmux is not installed on this host." : "No tmux server is running on this host.";
        return result({ sessions: [], note });
      }
      const sessions = parseSessions(stdout).map((session) => ({ ...session, name: scrub(session.name) }));
      return result({ sessions });
    },
  );

  server.registerTool(
    "host_capture_pane",
    {
      title: "Read a host tmux pane",
      description:
        "Returns the recent text of a tmux pane on this host (secrets redacted, at most 4096 bytes, newest kept). " +
        "target is a tmux target such as main, main:1, main:1.0 or %3.",
      inputSchema: {
        target: targetSchema,
        lines: z.number().int().min(1).max(MAX_CAPTURE_LINES).default(DEFAULT_CAPTURE_LINES),
      },
      outputSchema: { target: z.string(), text: z.string(), truncated: z.boolean() },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ target, lines }) => {
      const capture = await capturePane(tmux, target, lines);
      if (capture === undefined) return failure(`Could not capture pane ${target}; it may not exist.`);
      return result({ target, ...capture });
    },
  );

  // Write tools. Each must be set to require approval in the ElevenLabs MCP server settings. Each
  // resolves its target to a pane id and holds that pane's lock for its whole run, so calls on one
  // pane never interleave.

  server.registerTool(
    "host_send_keys",
    {
      title: "Send keys to a host tmux pane",
      description:
        "Sends keys to a tmux pane on this host, in order. Each item is either a key name (Enter, Escape, Tab, " +
        "BSpace, Space, Up, Down, Left, Right, Home, End, PageUp, PageDown, C-a to C-z, M-<letter>, F1 to F12), " +
        "sent as that key, or text, typed literally. Text may not contain newlines, control or invisible " +
        "formatting characters; send an Enter item instead of a newline.",
      inputSchema: {
        target: targetSchema,
        keys: z
          .array(
            z
              .string()
              .min(1)
              .max(MAX_KEY_LENGTH)
              .refine((item) => isKeyName(item) || !hasUnsafeCharacters(item), {
                message: "Text may not contain control or formatting characters; send a key name such as Enter",
              }),
          )
          .min(1)
          .max(MAX_KEYS),
      },
      outputSchema: { ok: z.boolean() },
      annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    },
    async ({ target, keys }, extra) =>
      withPane(host, target, extra.signal, async (pane) => {
        for (const item of keys) {
          const { code } = await tmux(sendKeyArgs(pane.id, item));
          if (code !== 0) return failure(`Could not send keys to pane ${target}; it may have closed.`);
        }
        return result({ ok: true });
      }),
  );

  server.registerTool(
    "host_run",
    {
      title: "Run a command in a host tmux pane",
      description:
        "Types a one-line shell command into a tmux pane whose shell is at its prompt, presses Enter, waits up " +
        "to 60 seconds for it to finish, then returns the pane's recent text (secrets redacted, at most 4096 " +
        "bytes, newest kept). timedOut is true when the command was still running after 60 seconds. Refused " +
        "while the pane is busy running something else.",
      inputSchema: {
        target: targetSchema,
        command: z
          .string()
          .min(1)
          .max(MAX_COMMAND_LENGTH)
          .refine((command) => !hasUnsafeCharacters(command), {
            message: "The command must be one line with no control or formatting characters",
          }),
      },
      outputSchema: { target: z.string(), text: z.string(), truncated: z.boolean(), timedOut: z.boolean() },
      annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
    },
    async ({ target, command }, extra) => {
      if (host.activeRuns >= MAX_CONCURRENT_RUNS) return failure(BUSY_MESSAGE);
      host.activeRuns += 1;
      try {
        return await withPane(host, target, extra.signal, (pane) => runCommand(host, target, pane, command, extra.signal));
      } finally {
        host.activeRuns -= 1;
      }
    },
  );

  server.registerTool(
    "host_new_window",
    {
      title: "Open a window in a host tmux session",
      description:
        "Opens a new window in a tmux session on this host and returns it as session:index. name is optional: " +
        "1 to 64 characters, no #, no leading -, no control or formatting characters.",
      inputSchema: {
        session: targetSchema,
        name: z
          .string()
          .max(MAX_WINDOW_NAME_LENGTH)
          .refine(isValidWindowName, {
            message: "A window name is 1 to 64 characters, with no #, no leading -, and no control characters",
          })
          .optional(),
      },
      outputSchema: { window: z.string() },
      annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: false },
    },
    async ({ session, name }, extra) =>
      withPane(host, session, extra.signal, async () => {
        const { stdout, code } = await tmux(newWindowArgs(session, name));
        const window = stdout.trim();
        if (code !== 0 || window === "") return failure(`Could not open a window in session ${session}.`);
        return result({ window: scrub(window) });
      }),
  );

  return server;
}

/** The pane `target` names now (a session or window target means its active pane), or undefined. */
async function readPane(tmux: TmuxExec, target: string): Promise<PaneInfo | undefined> {
  const { stdout, code } = await tmux(paneInfoArgs(target));
  return code === 0 ? parsePaneInfo(stdout) : undefined;
}

/**
 * Resolves `target` to its pane and runs `body` holding that pane's lock. An abort while waiting
 * or running ends the call with a tool error (nobody is listening by then) and releases the lock.
 */
async function withPane(
  host: HostState,
  target: string,
  signal: AbortSignal | undefined,
  body: (pane: PaneInfo) => Promise<CallToolResult>,
): Promise<CallToolResult> {
  const pane = await readPane(host.tmux, target);
  if (pane === undefined) return failure(`Could not find pane ${target}; it may not exist.`);
  try {
    return await host.locks.run(pane.id, signal, () => body(pane));
  } catch (error) {
    if (error instanceof AbortedError) return failure("The request was cancelled.");
    throw error;
  }
}

/** True when the pane's shell is at its prompt: no job owns the terminal's foreground. */
async function isAtPrompt(ps: ProcessExec, pane: PaneInfo): Promise<boolean | undefined> {
  const { stdout, code } = await ps(foregroundGroupArgs(pane.pid));
  if (code !== 0) return undefined;
  const group = parseForegroundGroup(stdout);
  return group === undefined ? undefined : group === pane.pid;
}

async function runCommand(
  host: HostState,
  target: string,
  resolved: PaneInfo,
  command: string,
  signal: AbortSignal | undefined,
): Promise<CallToolResult> {
  const { tmux, ps, runWait } = host;
  // Read the pane again under its lock: a call that held it may have changed what is running.
  const pane = await readPane(tmux, resolved.id);
  if (pane === undefined) return failure(`Could not find pane ${target}; it may have closed.`);
  if (pane.inMode) return failure(`Pane ${target} is in copy mode; not typing into it.`);
  const atPrompt = shellName(pane.command) !== undefined && (await isAtPrompt(ps, pane)) === true;
  if (!atPrompt) {
    return failure(`Pane ${target} is busy running ${scrub(pane.command) || "something"}; not typing into it.`);
  }

  // The command is typed literally even when it spells a key name, then Enter runs it.
  for (const args of [sendTextArgs(pane.id, command), sendKeyArgs(pane.id, "Enter")]) {
    const { code } = await tmux(args);
    if (code !== 0) return failure(`Could not send the command to pane ${target}.`);
  }

  const finished = await waitForPrompt(ps, pane, runWait, signal);
  if (finished === undefined) return failure(`Pane ${target} closed while the command ran.`);

  const capture = await capturePane(tmux, pane.id, DEFAULT_CAPTURE_LINES);
  if (capture === undefined) return failure(`Could not capture pane ${target} after running the command.`);
  return result({ target, ...capture, timedOut: !finished });
}

/** The pane's last `lines` lines, capped and redacted, or undefined when tmux cannot capture it. */
async function capturePane(
  tmux: TmuxExec,
  target: string,
  lines: number,
): Promise<{ text: string; truncated: boolean } | undefined> {
  const { stdout, code } = await tmux(capturePaneArgs(target, lines));
  if (code !== 0) return undefined;
  // Cap first so scrubbing time stays bounded, scrub, then cap again in case a replacement grew the text.
  const capped = trimCapture(stdout, lines, MAX_CAPTURE_BYTES);
  const scrubbed = trimCapture(scrub(capped.text), lines, MAX_CAPTURE_BYTES);
  return { text: scrubbed.text, truncated: capped.truncated || scrubbed.truncated };
}

/**
 * Polls until the pane's shell owns the terminal's foreground again. Resolves true when it does,
 * false at the timeout, and undefined when the shell is gone (the pane closed). Rejects with
 * `AbortedError` when `signal` aborts.
 */
async function waitForPrompt(
  ps: ProcessExec,
  pane: PaneInfo,
  wait: RunWait,
  signal: AbortSignal | undefined,
): Promise<boolean | undefined> {
  const deadline = Date.now() + wait.timeoutMs;
  await delay(wait.settleMs, signal);
  for (;;) {
    if (signal?.aborted) throw new AbortedError();
    const atPrompt = await isAtPrompt(ps, pane);
    if (atPrompt === undefined) return undefined;
    if (atPrompt) return true;
    if (Date.now() >= deadline) return false;
    await delay(wait.pollMs, signal);
  }
}

/** The request's path, or undefined when the target cannot be parsed (`//[`). */
function requestPath(url: string | undefined): string | undefined {
  try {
    return new URL(url ?? "/", "http://localhost").pathname;
  } catch {
    return undefined;
  }
}

function result(structured: Record<string, unknown>): CallToolResult {
  return { content: [{ type: "text", text: JSON.stringify(structured) }], structuredContent: structured };
}

function failure(message: string): CallToolResult {
  return { content: [{ type: "text", text: message }], isError: true };
}

function rpcError(code: number, message: string) {
  return { jsonrpc: "2.0", error: { code, message }, id: null };
}

function sendJSON(
  res: http.ServerResponse,
  status: number,
  body: unknown,
  headers: Record<string, string> = {},
): void {
  res.writeHead(status, { "Content-Type": "application/json", ...headers });
  res.end(JSON.stringify(body));
}

/** Reads the request body as UTF-8, or resolves undefined once it exceeds `limit` bytes. */
function readBody(req: http.IncomingMessage, limit: number): Promise<string | undefined> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    let done = false;
    req.on("data", (chunk: Buffer) => {
      if (done) return;
      size += chunk.length;
      if (size > limit) {
        done = true;
        req.resume();
        return resolve(undefined);
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (!done) resolve(Buffer.concat(chunks).toString("utf8"));
    });
    req.on("error", reject);
  });
}
