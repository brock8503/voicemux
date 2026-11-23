import { afterEach, describe, expect, it } from "vitest";
import { LIST_PANES_ARGS, trimCapture } from "../src/tmux.js";
import { captureTmux, connect, start, structured, type Running } from "./helpers.js";

type Capture = { target: string; text: string; truncated: boolean };

describe("host_capture_pane", () => {
  let running: Running;
  afterEach(() => running.close());

  it("captures 60 lines by default", async () => {
    const tmux = captureTmux("$ ls\nfile\n");
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main:1.0" } });

    expect(tmux.calls).toEqual([LIST_PANES_ARGS, ["capture-pane", "-p", "-J", "-t", "%1", "-S", "-60"]]);
    expect(result.isError).toBeFalsy();
    expect(structured<Capture>(result)).toEqual({ target: "main:1.0", text: "$ ls\nfile", truncated: false });
    await client.close();
  });

  it("passes the requested line count and keeps only that many lines", async () => {
    const tmux = captureTmux("one\ntwo\nthree\nfour\n");
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "%3", lines: 2 } });

    expect(tmux.calls).toEqual([LIST_PANES_ARGS, ["capture-pane", "-p", "-J", "-t", "%3", "-S", "-2"]]);
    expect(structured<Capture>(result)).toEqual({ target: "%3", text: "three\nfour", truncated: true });
    await client.close();
  });

  it("caps the text at 4096 bytes and keeps the tail", async () => {
    const lines = Array.from({ length: 200 }, (_, i) => `line ${String(i).padStart(3, "0")} ${"x".repeat(40)}`);
    const tmux = captureTmux(lines.join("\n") + "\n");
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
    const tmux = captureTmux("$ env\nGITHUB_TOKEN=abc123xyz\n");
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main" } });

    expect(structured<Capture>(result).text).toBe("$ env\nGITHUB_TOKEN=[redacted]");
    await client.close();
  });

  it("reports a tool error when tmux cannot capture the pane", async () => {
    const tmux = captureTmux(undefined);
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main" } });

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("main");
    await client.close();
  });

  it("refuses a target with no exact match, without capturing", async () => {
    const tmux = captureTmux("secret\n");
    running = await start(tmux.exec);
    const client = await connect(running);

    for (const target of ["nope", "ma", "logs", "main:log"]) {
      const result = await client.callTool({ name: "host_capture_pane", arguments: { target } });
      expect(result.isError, target).toBe(true);
      expect(JSON.stringify(result.content)).toContain(`No such target: ${target}`);
    }
    expect(tmux.calls.every((call) => call[0] === "list-panes")).toBe(true);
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
