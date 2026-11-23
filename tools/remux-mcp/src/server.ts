import http from "node:http";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { scrub } from "./redact.js";
import {
  capturePaneArgs,
  DEFAULT_CAPTURE_LINES,
  LIST_SESSIONS_ARGS,
  MAX_CAPTURE_BYTES,
  MAX_CAPTURE_LINES,
  parseSessions,
  TMUX_NOT_FOUND,
  trimCapture,
  type TmuxExec,
} from "./tmux.js";
import { assertUsableToken, bearerChecker, TARGET_PATTERN } from "./validate.js";

export interface CreateServerOptions {
  /** The bearer token every request must present; at least 32 characters. */
  token: string;
  tmux: TmuxExec;
  /** Browser origins allowed to call the server. A request with any other `Origin` is refused. */
  allowedOrigins?: string[];
}

export const MCP_PATH = "/mcp";
const MAX_BODY_BYTES = 1024 * 1024;

const VERSION = "0.1.0";

/** The HTTP server for the MCP endpoint. It does not listen; the caller binds it (to 127.0.0.1). */
export function createServer(opts: CreateServerOptions): http.Server {
  assertUsableToken(opts.token);
  const isAuthorized = bearerChecker(opts.token);
  const allowedOrigins = new Set(opts.allowedOrigins ?? []);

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

    handleMCP(req, res, opts.tmux).catch(() => {
      if (!res.headersSent) sendJSON(res, 500, rpcError(-32603, "Internal error"));
      else res.end();
    });
  });
}

async function handleMCP(req: http.IncomingMessage, res: http.ServerResponse, tmux: TmuxExec): Promise<void> {
  const body = await readBody(req, MAX_BODY_BYTES);
  if (body === undefined) return sendJSON(res, 413, rpcError(-32600, "Request body too large"), { Connection: "close" });
  let parsed: unknown;
  try {
    parsed = JSON.parse(body);
  } catch {
    return sendJSON(res, 400, rpcError(-32700, "Parse error"));
  }
  // A fresh server and transport per request, as the SDK recommends for stateless servers.
  const server = buildMCPServer(tmux);
  const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  res.on("close", () => {
    void transport.close();
    void server.close();
  });
  await server.connect(transport);
  await transport.handleRequest(req, res, parsed);
}

function buildMCPServer(tmux: TmuxExec): McpServer {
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
        target: z.string().regex(TARGET_PATTERN, "Not a valid tmux target"),
        lines: z.number().int().min(1).max(MAX_CAPTURE_LINES).default(DEFAULT_CAPTURE_LINES),
      },
      outputSchema: { target: z.string(), text: z.string(), truncated: z.boolean() },
      annotations: { readOnlyHint: true, openWorldHint: false },
    },
    async ({ target, lines }) => {
      const { stdout, code } = await tmux(capturePaneArgs(target, lines));
      if (code !== 0) return failure(`Could not capture pane ${target}; it may not exist.`);
      // Cap first so scrubbing time stays bounded, scrub, then cap again in case a replacement grew the text.
      const capped = trimCapture(stdout, lines, MAX_CAPTURE_BYTES);
      const scrubbed = trimCapture(scrub(capped.text), lines, MAX_CAPTURE_BYTES);
      return result({ target, text: scrubbed.text, truncated: capped.truncated || scrubbed.truncated });
    },
  );

  return server;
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
