import { afterEach, describe, expect, it } from "vitest";
import { trimCapture } from "../src/tmux.js";
import { connect, fakeTmux, start, structured, type Running } from "./helpers.js";

type Capture = { target: string; text: string; truncated: boolean };

describe("host_capture_pane", () => {
  let running: Running;
  afterEach(() => running.close());

  it("captures 60 lines by default", async () => {
    const tmux = fakeTmux(() => ({ stdout: "$ ls\nfile\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main:1.0" } });

    expect(tmux.calls).toEqual([["capture-pane", "-p", "-J", "-t", "main:1.0", "-S", "-60"]]);
    expect(result.isError).toBeFalsy();
    expect(structured<Capture>(result)).toEqual({ target: "main:1.0", text: "$ ls\nfile", truncated: false });
    await client.close();
  });

  it("passes the requested line count and keeps only that many lines", async () => {
    const tmux = fakeTmux(() => ({ stdout: "one\ntwo\nthree\nfour\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "%3", lines: 2 } });

    expect(tmux.calls).toEqual([["capture-pane", "-p", "-J", "-t", "%3", "-S", "-2"]]);
    expect(structured<Capture>(result)).toEqual({ target: "%3", text: "three\nfour", truncated: true });
    await client.close();
  });

  it("caps the text at 4096 bytes and keeps the tail", async () => {
    const lines = Array.from({ length: 200 }, (_, i) => `line ${String(i).padStart(3, "0")} ${"x".repeat(40)}`);
    const tmux = fakeTmux(() => ({ stdout: lines.join("\n") + "\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main", lines: 2000 } });

    const body = structured<Capture>(result);
    expect(body.truncated).toBe(true);
    expect(Buffer.byteLength(body.text, "utf8")).toBeLessThanOrEqual(4096);
    expect(body.text.endsWith(lines[199]!)).toBe(true);
    expect(body.text.startsWith("line ")).toBe(true);
    await client.close();
  });

  it("redacts secrets in the capture", async () => {
    const tmux = fakeTmux(() => ({ stdout: "$ env\nGITHUB_TOKEN=abc123xyz\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main" } });

    expect(structured<Capture>(result).text).toBe("$ env\nGITHUB_TOKEN=[redacted]");
    await client.close();
  });

  it("reports a tool error when tmux cannot capture the pane", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 1 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "nope" } });

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("nope");
    await client.close();
  });
});

describe("trimCapture", () => {
  it("drops trailing blank and whitespace-only lines", () => {
    expect(trimCapture("a\nb\n   \n\t\n\n", 60)).toEqual({ text: "a\nb", truncated: false });
  });

  it("starts a cut capture on a line boundary", () => {
    const text = "aaaa\nbbbb\ncccc";
    expect(trimCapture(text, 60, 7)).toEqual({ text: "cccc", truncated: true });
  });

  it("keeps a cut exactly on a line boundary", () => {
    expect(trimCapture("aaaa\nbbbb", 60, 4)).toEqual({ text: "bbbb", truncated: true });
  });

  it("cuts a single over-long line on a character boundary", () => {
    const text = "é".repeat(10);
    const { text: kept, truncated } = trimCapture(text, 60, 5);
    expect(truncated).toBe(true);
    expect(kept).toBe("éé");
  });
});
