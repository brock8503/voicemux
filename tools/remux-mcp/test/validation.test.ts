import { afterEach, describe, expect, it } from "vitest";
import { isValidTarget } from "../src/validate.js";
import { captureTmux, connect, fakeTmux, start, type Running } from "./helpers.js";

const hostile = [
  "foo; rm -rf ~",
  "main && reboot",
  "$(whoami)",
  "`id`",
  "a|b",
  "a b",
  "a\nb",
  "a\tb",
  "main'",
  'main"',
  "a>b",
  "a/b",
  "a\\b",
  "",
  "x".repeat(65),
];

describe("isValidTarget", () => {
  it("accepts tmux session, window and pane targets", () => {
    for (const target of ["main", "main:1", "main:1.0", "%12", "@3", "$1", "my_session-2", "a.b", "x".repeat(64)]) {
      expect(isValidTarget(target), target).toBe(true);
    }
  });

  it("rejects shell metacharacters, whitespace, empty and long targets", () => {
    for (const target of hostile) expect(isValidTarget(target), JSON.stringify(target)).toBe(false);
  });
});

describe("host_capture_pane argument validation", () => {
  let running: Running;
  afterEach(() => running.close());

  it("rejects a hostile target without running tmux", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    for (const target of hostile) {
      const result = await client.callTool({ name: "host_capture_pane", arguments: { target } });
      expect(result.isError, JSON.stringify(target)).toBe(true);
    }
    expect(tmux.calls).toEqual([]);
    await client.close();
  });

  it("rejects line counts outside 1 to 2000 and non-integers", async () => {
    const tmux = captureTmux("");
    running = await start(tmux.exec);
    const client = await connect(running);

    for (const lines of [0, -5, 2001, 1.5, "60", "-60; rm"]) {
      const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main", lines } });
      expect(result.isError, JSON.stringify(lines)).toBe(true);
    }
    expect(tmux.calls).toEqual([]);

    for (const lines of [1, 2000]) {
      const result = await client.callTool({ name: "host_capture_pane", arguments: { target: "main", lines } });
      expect(result.isError).toBeFalsy();
    }
    expect(tmux.calls.filter((args) => args[0] === "capture-pane").map((args) => args.at(-1))).toEqual(["-1", "-2000"]);
    await client.close();
  });
});
