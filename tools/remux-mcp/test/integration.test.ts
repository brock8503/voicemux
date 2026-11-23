import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { execPs, execTmux, foregroundGroupArgs, parseForegroundGroup, shellName, type TmuxExec } from "../src/tmux.js";
import type { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { connect, start, structured, type Running } from "./helpers.js";

/**
 * Drives a real tmux through the real server. Opt in with REMUX_MCP_INTEGRATION=1. It runs its own
 * tmux server on a dedicated socket (`-L`), so it never touches the user's sessions; production
 * always uses the default server.
 */
const SOCKET = "remux-mcp-test";
const testTmux: TmuxExec = (args) => execTmux(["-L", SOCKET, ...args]);
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** Waits up to 15 s for the pane's shell to be running and to have drawn its prompt. */
async function waitForPrompt(): Promise<boolean> {
  const deadline = Date.now() + 15_000;
  while (Date.now() < deadline) {
    const command = await testTmux(["display-message", "-p", "-t", "it", "#{pane_current_command}"]);
    const screen = await testTmux(["capture-pane", "-p", "-t", "it"]);
    if (shellName(command.stdout.trim()) !== undefined && screen.stdout.trim() !== "") return true;
    await sleep(100);
  }
  return false;
}

type Run = { text: string; timedOut: boolean };
const lines = (text: string) => text.split("\n").map((line) => line.trim());

describe.skipIf(process.env.REMUX_MCP_INTEGRATION !== "1")("integration with a real tmux", () => {
  let running: Running | undefined;

  beforeAll(async () => {
    await testTmux(["kill-server"]);
    // -f /dev/null keeps the user's tmux.conf out of the test server, and a plain /bin/sh (no
    // profile) keeps slow login scripts and prompts out of the timings.
    const started = await testTmux(["-f", "/dev/null", "new-session", "-d", "-s", "it", "/bin/sh"]);
    expect(started.code).toBe(0);
    // Wait for the shell to finish starting and draw its prompt, so host_run types at a prompt.
    expect(await waitForPrompt()).toBe(true);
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

  it("leaves tmux format and #() syntax in typed text and commands unexpanded", async () => {
    const client = await connect(running!);

    const typed = await client.callTool({
      name: "host_send_keys",
      arguments: { target: "it", keys: ["#{host}#(echo PWNED)"] },
    });
    expect(typed.isError).toBeFalsy();
    await sleep(300);
    const screen = await client.callTool({ name: "host_capture_pane", arguments: { target: "it" } });
    const shown = structured<{ text: string }>(screen).text;
    expect(shown).toContain("#{host}#(echo PWNED)");
    // Clear the half-typed line before the next command.
    await client.callTool({ name: "host_send_keys", arguments: { target: "it", keys: ["C-u"] } });

    const run = await client.callTool({ name: "host_run", arguments: { target: "it", command: "echo '#{host}#(echo PWNED)'" } });
    expect(lines(structured<Run>(run).text)).toContain("#{host}#(echo PWNED)");

    const named = await client.callTool({ name: "host_new_window", arguments: { session: "it", name: "#{host}" } });
    expect(named.isError).toBe(true);
    await client.close();
  }, 70_000);

  it("waits for a command that runs for a while", async () => {
    const client = await connect(running!);

    const started = Date.now();
    const result = await client.callTool({ name: "host_run", arguments: { target: "it", command: "sleep 2; echo slept" } });

    expect(result.isError).toBeFalsy();
    const body = structured<Run>(result);
    expect(body.timedOut).toBe(false);
    expect(Date.now() - started).toBeGreaterThanOrEqual(1_900);
    expect(lines(body.text)).toContain("slept");
    await client.close();
  }, 70_000);

  it("refuses to type into a script waiting on read, though tmux names it a shell", async () => {
    const client: Client = await connect(running!);

    await client.callTool({ name: "host_send_keys", arguments: { target: "it", keys: ["sh -c 'read x'", "Enter"] } });
    // Wait until the script owns the terminal, while tmux still names a shell as the command.
    const { stdout: pid } = await testTmux(["display-message", "-p", "-t", "it", "#{pane_pid}"]);
    let scriptRunning = false;
    for (const deadline = Date.now() + 5_000; Date.now() < deadline && !scriptRunning; await sleep(50)) {
      const group = parseForegroundGroup((await execPs(foregroundGroupArgs(Number(pid.trim())))).stdout);
      const { stdout: command } = await testTmux(["display-message", "-p", "-t", "it", "#{pane_current_command}"]);
      scriptRunning = group !== undefined && group !== Number(pid.trim()) && shellName(command.trim()) !== undefined;
    }
    expect(scriptRunning).toBe(true);

    const result = await client.callTool({ name: "host_run", arguments: { target: "it", command: "echo typed" } });

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("busy");
    await client.callTool({ name: "host_send_keys", arguments: { target: "it", keys: ["C-c"] } });
    await client.close();
  }, 70_000);
});
