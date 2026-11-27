import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { createServer } from "../src/server.js";
import { connect, fakeTmux, start, TOKEN, type FakeTmux, type Running } from "./helpers.js";

const listTools = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} });
const mcpHeaders = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };

describe("auth", () => {
  let tmux: FakeTmux;
  let running: Running;

  beforeEach(async () => {
    tmux = fakeTmux(() => ({ stdout: "", code: 0 }));
    running = await start(tmux.exec, { allowedOrigins: ["https://allowed.example"] });
  });
  afterEach(() => running.close());

  async function expectUnauthorized(response: Response) {
    expect(response.status).toBe(401);
    expect(response.headers.get("www-authenticate")).toBe("Bearer");
    const body = await response.text();
    expect(body).not.toContain("host_list_sessions");
    expect(body).not.toContain("tools");
  }

  it("rejects a request with no Authorization header", async () => {
    await expectUnauthorized(await fetch(`${running.url}/mcp`, { method: "POST", headers: mcpHeaders, body: listTools }));
    expect(tmux.calls).toEqual([]);
  });

  it("rejects a wrong token", async () => {
    const response = await fetch(`${running.url}/mcp`, {
      method: "POST",
      headers: { ...mcpHeaders, Authorization: "Bearer wrong-token-0123456789abcdef0123456789" },
      body: listTools,
    });
    await expectUnauthorized(response);
  });

  it("rejects a token that is a prefix or extension of the right one", async () => {
    for (const token of [TOKEN.slice(0, -1), TOKEN + "x", ""]) {
      const response = await fetch(`${running.url}/mcp`, {
        method: "POST",
        headers: { ...mcpHeaders, Authorization: `Bearer ${token}` },
        body: listTools,
      });
      await expectUnauthorized(response);
    }
  });

  it("rejects the right token under another scheme", async () => {
    for (const header of [`Basic ${TOKEN}`, TOKEN, `Bearer  ${TOKEN}x`]) {
      const response = await fetch(`${running.url}/mcp`, {
        method: "POST",
        headers: { ...mcpHeaders, Authorization: header },
        body: listTools,
      });
      await expectUnauthorized(response);
    }
  });

  it("requires the token on GET, DELETE and unknown paths too", async () => {
    await expectUnauthorized(await fetch(`${running.url}/mcp`, { method: "GET", headers: mcpHeaders }));
    await expectUnauthorized(await fetch(`${running.url}/mcp`, { method: "DELETE", headers: mcpHeaders }));
    await expectUnauthorized(await fetch(`${running.url}/`, { method: "GET" }));
    await expectUnauthorized(await fetch(`${running.url}/other`, { method: "POST", headers: mcpHeaders, body: listTools }));
  });

  it("lists both read tools with the right token", async () => {
    const client = await connect(running);
    const { tools } = await client.listTools();
    const names = tools.map((tool) => tool.name);
    expect(names).toContain("host_list_sessions");
    expect(names).toContain("host_capture_pane");
    for (const name of names) expect(name.startsWith("host_")).toBe(true);
    await client.close();
  });

  it("accepts the scheme in any case", async () => {
    const response = await fetch(`${running.url}/mcp`, {
      method: "POST",
      headers: { ...mcpHeaders, Authorization: `bearer ${TOKEN}` },
      body: listTools,
    });
    expect(response.status).toBe(200);
    expect(await response.text()).toContain("host_list_sessions");
  });

  it("answers 404 on unknown paths and 405 on GET and DELETE once authorized", async () => {
    const auth = { ...mcpHeaders, Authorization: `Bearer ${TOKEN}` };
    expect((await fetch(`${running.url}/other`, { method: "POST", headers: auth, body: listTools })).status).toBe(404);
    const get = await fetch(`${running.url}/mcp`, { method: "GET", headers: auth });
    expect(get.status).toBe(405);
    expect(get.headers.get("allow")).toBe("POST");
    expect((await fetch(`${running.url}/mcp`, { method: "DELETE", headers: auth })).status).toBe(405);
  });

  it("answers 400, and keeps serving, for a request target that is not a URL", async () => {
    const { request } = await import("node:http");
    const { port } = new URL(running.url);
    const status = await new Promise<number>((resolve, reject) => {
      const req = request(
        { host: "127.0.0.1", port, method: "GET", path: "//[", headers: { Authorization: `Bearer ${TOKEN}` } },
        (res) => {
          res.resume();
          resolve(res.statusCode ?? 0);
        },
      );
      req.on("error", reject);
      req.end();
    });
    expect(status).toBe(400);
    const client = await connect(running);
    expect((await client.listTools()).tools.length).toBeGreaterThan(0);
    await client.close();
  });

  it("rejects an Origin that is not allowed, even with the right token", async () => {
    const response = await fetch(`${running.url}/mcp`, {
      method: "POST",
      headers: { ...mcpHeaders, Authorization: `Bearer ${TOKEN}`, Origin: "https://evil.example" },
      body: listTools,
    });
    expect(response.status).toBe(403);
    expect(await response.text()).not.toContain("host_list_sessions");
  });

  it("accepts an allowed Origin", async () => {
    const response = await fetch(`${running.url}/mcp`, {
      method: "POST",
      headers: { ...mcpHeaders, Authorization: `Bearer ${TOKEN}`, Origin: "https://allowed.example" },
      body: listTools,
    });
    expect(response.status).toBe(200);
  });

  /** POSTs to /mcp with node:http, sending `body` in chunks, and reports the status or the socket error. */
  async function rawPost(
    headers: Record<string, string>,
    body: Buffer | undefined,
  ): Promise<{ status?: number; error?: string }> {
    const { request } = await import("node:http");
    const { port } = new URL(running.url);
    return new Promise((resolve) => {
      const req = request(
        { host: "127.0.0.1", port, method: "POST", path: "/mcp", headers: { ...mcpHeaders, ...headers } },
        (res) => {
          res.resume();
          resolve({ status: res.statusCode });
        },
      );
      req.on("error", (error: NodeJS.ErrnoException) => resolve({ error: error.code }));
      if (body === undefined) {
        req.flushHeaders();
        return;
      }
      for (let offset = 0; offset < body.length; offset += 64 * 1024) req.write(body.subarray(offset, offset + 64 * 1024));
      req.end();
    });
  }

  it("rejects a declared oversized body before reading it", async () => {
    const outcome = await rawPost({ Authorization: `Bearer ${TOKEN}`, "Content-Length": String(2 * 1024 * 1024) }, undefined);
    expect(outcome).toEqual({ status: 413 });
  });

  it("rejects an oversized chunked body", async () => {
    // The server answers 413 and closes once the limit is passed, which may cut off the upload, so a
    // reset on the client's side of the socket counts as the same refusal.
    const outcome = await rawPost({ Authorization: `Bearer ${TOKEN}` }, Buffer.alloc(2 * 1024 * 1024, "x"));
    if (outcome.status !== undefined) expect(outcome.status).toBe(413);
    else expect(["EPIPE", "ECONNRESET"]).toContain(outcome.error);
    expect(tmux.calls).toEqual([]);
  });

  it("rejects a body that is not JSON", async () => {
    const response = await fetch(`${running.url}/mcp`, {
      method: "POST",
      headers: { ...mcpHeaders, Authorization: `Bearer ${TOKEN}` },
      body: "{not json",
    });
    expect(response.status).toBe(400);
  });
});

describe("token requirements", () => {
  const tmux = fakeTmux(() => ({ stdout: "", code: 0 }));

  it("refuses to create a server with a missing or short token", () => {
    expect(() => createServer({ token: "", tmux: tmux.exec })).toThrow(/VOICEMUX_MCP_TOKEN/);
    expect(() => createServer({ token: "x".repeat(31), tmux: tmux.exec })).toThrow(/32/);
    expect(() => createServer({ token: "x".repeat(32), tmux: tmux.exec })).not.toThrow();
  });
});
