import type { AddressInfo } from "node:net";
import type { Server } from "node:http";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { createServer, type CreateServerOptions } from "../src/server.js";
import type { TmuxExec } from "../src/tmux.js";

export const TOKEN = "test-token-0123456789abcdef0123456789";

export interface FakeTmux {
  exec: TmuxExec;
  calls: string[][];
}

/** A `TmuxExec` that records each call and answers with `reply`. */
export function fakeTmux(reply: (args: string[]) => { stdout: string; code: number }): FakeTmux {
  const calls: string[][] = [];
  return {
    calls,
    exec: async (args) => {
      calls.push(args);
      return reply(args);
    },
  };
}

export interface Running {
  url: string;
  close: () => Promise<void>;
}

export async function start(
  tmux: TmuxExec,
  extra: Partial<Omit<CreateServerOptions, "tmux">> = {},
): Promise<Running> {
  const server: Server = createServer({ token: TOKEN, tmux, ...extra });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address() as AddressInfo;
  return {
    url: `http://127.0.0.1:${port}`,
    close: () =>
      new Promise<void>((resolve, reject) => {
        server.closeAllConnections();
        server.close((error) => (error ? reject(error) : resolve()));
      }),
  };
}

/** An MCP client connected to `/mcp` with the right bearer token. */
export async function connect(running: Running, token = TOKEN): Promise<Client> {
  const client = new Client({ name: "remux-mcp-test", version: "0.0.0" });
  const transport = new StreamableHTTPClientTransport(new URL(`${running.url}/mcp`), {
    requestInit: { headers: { Authorization: `Bearer ${token}` } },
  });
  await client.connect(transport);
  return client;
}

/** The parsed `structuredContent` of a tool result. */
export function structured<T>(result: Awaited<ReturnType<Client["callTool"]>>): T {
  return result.structuredContent as T;
}
