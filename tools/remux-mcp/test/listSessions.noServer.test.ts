import { afterEach, describe, expect, it } from "vitest";
import { connect, fakeTmux, start, structured, type Running } from "./helpers.js";

type Sessions = { sessions: unknown[]; note?: string };

describe("host_list_sessions without a tmux server", () => {
  let running: Running;
  afterEach(() => running.close());

  it("returns no sessions and a note when tmux exits nonzero", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 1 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_list_sessions", arguments: {} });

    expect(result.isError).toBeFalsy();
    const body = structured<Sessions>(result);
    expect(body.sessions).toEqual([]);
    expect(body.note).toMatch(/no tmux server/i);
    await client.close();
  });

  it("says when tmux is not installed", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 127 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_list_sessions", arguments: {} });

    expect(result.isError).toBeFalsy();
    const body = structured<Sessions>(result);
    expect(body.sessions).toEqual([]);
    expect(body.note).toMatch(/not installed/i);
    await client.close();
  });

  it("returns a tool error, not an HTTP 500, when running tmux throws", async () => {
    running = await start(async () => {
      throw new Error("spawn failed");
    });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_list_sessions", arguments: {} });

    expect(result.isError).toBe(true);
    await client.close();
  });
});
