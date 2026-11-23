import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { execTmux, shellName, type TmuxExec } from "../src/tmux.js";
import { connect, start, structured, type Running } from "./helpers.js";

/**
 * Drives a real tmux through the real server. Opt in with REMUX_MCP_INTEGRATION=1. It runs its own
 * tmux server on a dedicated socket (`-L`), so it never touches the user's sessions; production
 * always uses the default server.
 */
const SOCKET = "remux-mcp-test";
const testTmux: TmuxExec = (args) => execTmux(["-L", SOCKET, ...args]);

describe.skipIf(process.env.REMUX_MCP_INTEGRATION !== "1")("integration with a real tmux", () => {
  let running: Running | undefined;

  beforeAll(async () => {
    await testTmux(["kill-server"]);
    // -f /dev/null keeps the user's tmux.conf out of the test server.
    const started = await testTmux(["-f", "/dev/null", "new-session", "-d", "-s", "it"]);
    expect(started.code).toBe(0);
    // Wait for the shell to finish starting and draw its prompt, so host_run types at a prompt.
    const deadline = Date.now() + 15_000;
    while (Date.now() < deadline) {
      const command = await testTmux(["display-message", "-p", "-t", "it", "#{pane_current_command}"]);
      const screen = await testTmux(["capture-pane", "-p", "-t", "it"]);
      if (shellName(command.stdout.trim()) !== undefined && screen.stdout.trim() !== "") break;
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    running = await start(testTmux);
  });

  afterAll(async () => {
    await running?.close();
    await testTmux(["kill-server"]);
  });

  it("runs a command in a pane and captures its output", async () => {
    const client = await connect(running!);

    const result = await client.callTool({ name: "host_run", arguments: { target: "it", command: "echo hello" } });

    expect(result.isError).toBeFalsy();
    const body = structured<{ text: string; timedOut: boolean }>(result);
    expect(body.timedOut).toBe(false);
    // The typed command line also contains "hello"; the output is a line of its own.
    expect(body.text.split("\n").map((line) => line.trim())).toContain("hello");
    await client.close();
  }, 70_000);
});
