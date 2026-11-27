import { type ChildProcess, execFileSync, spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import {
  execPs,
  execTmux,
  parseProcesses,
  PROCESS_LIST_ARGS,
  readStdin,
  shellName,
  terminalState,
  type TmuxExec,
} from "../src/tmux.js";
import { connect, start, structured, type Running } from "./helpers.js";

/**
 * Drives a real tmux through the real server. Opt in with VOICEMUX_MCP_INTEGRATION=1. It runs its own
 * tmux server on a dedicated socket (`-L`), so it never touches the user's sessions; production
 * always uses the default server.
 *
 * Two real interactive shells: `it` is bash with a prompt that takes a second to expand (like a git
 * prompt), so the shell owns the terminal for a while after each command without having drawn its
 * prompt; `plain` is /bin/sh with its default prompt. `nojc` is bash with job control off, so the
 * programs it runs share its process group.
 *
 * Two panes whose own process is a shell running a script (`sh -c '...'`), where tmux names the pane
 * `sh` even while a program runs: `py` runs python3 (or cat, without python3), `readx` waits on
 * `read`. And a session `production` with a window `b`, for exact target matching.
 *
 * `redirected` is an interactive bash (`-i`) whose standard input is a FIFO: it draws its prompt on
 * the terminal and owns it, but reads its commands from the FIFO, which a writer outside tmux holds
 * open.
 */
const SOCKET = "voicemux-mcp-test";
const SLOW_PROMPT = "$(sleep 1)$ ";
const testTmux: TmuxExec = (args) => execTmux(["-L", SOCKET, ...args]);
const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** Waits up to 15 s for the pane's shell to be running and to have drawn its prompt. */
async function waitForPrompt(target: string): Promise<boolean> {
  const deadline = Date.now() + 15_000;
  while (Date.now() < deadline) {
    const command = await testTmux(["display-message", "-p", "-t", target, "#{pane_current_command}"]);
    const screen = await testTmux(["capture-pane", "-p", "-t", target]);
    if (shellName(command.stdout.trim()) !== undefined && screen.stdout.trim() !== "") return true;
    await sleep(100);
  }
  return false;
}

type Run = { text: string; timedOut: boolean };
const lines = (text: string) => text.split("\n").map((line) => line.trim());

describe.skipIf(process.env.VOICEMUX_MCP_INTEGRATION !== "1")("integration with a real tmux", () => {
  let running: Running | undefined;
  const fifoDir = mkdtempSync(join(tmpdir(), "voicemux-mcp-fifo-"));
  const fifo = join(fifoDir, "commands");
  let fifoWriter: ChildProcess | undefined;

  async function run(target: string, command: string) {
    const client = await connect(running!);
    const started = Date.now();
    const result = await client.callTool({ name: "host_run", arguments: { target, command } });
    await client.close();
    return { result, body: structured<Run>(result), elapsed: Date.now() - started };
  }

  async function sendKeys(target: string, keys: string[]) {
    const client = await connect(running!);
    const result = await client.callTool({ name: "host_send_keys", arguments: { target, keys } });
    await client.close();
    return result;
  }

  beforeAll(async () => {
    await testTmux(["kill-server"]);
    // -f /dev/null keeps the user's tmux.conf out of the test server.
    const slow = ["new-session", "-d", "-s", "it", "-e", `PS1=${SLOW_PROMPT}`, "bash", "--norc", "--noprofile"];
    expect((await testTmux(["-f", "/dev/null", ...slow])).code).toBe(0);
    expect((await testTmux(["new-session", "-d", "-s", "plain", "/bin/sh"])).code).toBe(0);
    expect((await testTmux(["new-session", "-d", "-s", "nojc", "-e", "PS1=$ ", "bash", "--norc", "--noprofile"])).code).toBe(0);
    const python = "if command -v python3 >/dev/null; then python3 -q; else cat; fi; exec bash --norc --noprofile -i";
    expect((await testTmux(["new-session", "-d", "-s", "py", "sh", "-c", python])).code).toBe(0);
    const prompt = "printf 'Continue? '; read x; exec bash --norc --noprofile -i";
    expect((await testTmux(["new-session", "-d", "-s", "readx", "sh", "-c", prompt])).code).toBe(0);
    expect((await testTmux(["new-session", "-d", "-s", "production", "-e", "PS1=$ ", "bash", "--norc", "--noprofile"])).code).toBe(0);
    expect((await testTmux(["new-window", "-d", "-t", "production", "-n", "b", "bash", "--norc", "--noprofile"])).code).toBe(0);
    execFileSync("mkfifo", [fifo]);
    // The shell's open of the FIFO waits for this writer, which lives outside the pane's terminal.
    fifoWriter = spawn("sh", ["-c", 'exec sleep 600 > "$1"', "sh", fifo], { stdio: "ignore" });
    const redirected = `exec bash --norc --noprofile -i < '${fifo}'`;
    const redirectedArgs = ["new-session", "-d", "-s", "redirected", "-e", "PS1=$ ", "bash", "--norc", "--noprofile", "-c", redirected];
    expect((await testTmux(redirectedArgs)).code).toBe(0);
    for (const target of ["it", "plain", "nojc", "production", "production:b", "redirected"]) {
      expect(await waitForPrompt(target), target).toBe(true);
    }
    running = await start(testTmux);
  });

  afterAll(async () => {
    await running?.close();
    await testTmux(["kill-server"]);
    fifoWriter?.kill();
    rmSync(fifoDir, { recursive: true, force: true });
  });

  it("runs a command in a pane and captures its output", async () => {
    const { result, body } = await run("it", "echo hello");

    expect(result.isError).toBeFalsy();
    expect(body.timedOut).toBe(false);
    // The typed command line also contains "hello"; the output is a line of its own.
    expect(lines(body.text)).toContain("hello");
  }, 70_000);

  it("leaves tmux format and #() syntax in typed text and commands unexpanded", async () => {
    const client = await connect(running!);

    const typed = await client.callTool({
      name: "host_send_keys",
      arguments: { target: "plain", keys: ["#{host}#(echo PWNED)"] },
    });
    expect(typed.isError).toBeFalsy();
    await sleep(300);
    const screen = await client.callTool({ name: "host_capture_pane", arguments: { target: "plain" } });
    expect(structured<{ text: string }>(screen).text).toContain("#{host}#(echo PWNED)");

    // host_run clears the half-typed line with C-u before typing.
    const { body } = await run("plain", "echo '#{host}#(echo PWNED)'");
    expect(lines(body.text)).toContain("#{host}#(echo PWNED)");
    expect(body.text).not.toContain("PWNED)echo");

    const named = await client.callTool({ name: "host_new_window", arguments: { session: "plain", name: "#{host}" } });
    expect(named.isError).toBe(true);
    await client.close();
  }, 70_000);

  for (const target of ["it", "plain"]) {
    it(`${target}: waits for a command that runs for a while`, async () => {
      const { result, body, elapsed } = await run(target, "sleep 2; echo slept");

      expect(result.isError).toBeFalsy();
      expect(body.timedOut).toBe(false);
      expect(elapsed).toBeGreaterThanOrEqual(1_900);
      expect(lines(body.text)).toContain("slept");
    }, 70_000);

    it(`${target}: finishes builtins promptly`, async () => {
      const echo = await run(target, "echo hi");
      expect(echo.body.timedOut).toBe(false);
      expect(echo.elapsed).toBeLessThan(10_000);
      expect(lines(echo.body.text)).toContain("hi");

      const cd = await run(target, "cd /tmp");
      expect(cd.body.timedOut).toBe(false);
      expect(cd.elapsed).toBeLessThan(10_000);

      const pwd = await run(target, "pwd");
      expect(lines(pwd.body.text).some((line) => line.endsWith("/tmp"))).toBe(true);
    }, 70_000);

    it(`${target}: clears a half-typed line before the command`, async () => {
      expect((await sendKeys(target, ["half typed junk"])).isError).toBeFalsy();
      await sleep(300);

      const { body } = await run(target, "echo cleared");

      expect(body.timedOut).toBe(false);
      expect(lines(body.text)).toContain("cleared");
      expect(body.text).not.toContain("junkecho");
    }, 70_000);
  }

  it("does not report done while the slow prompt is still drawing", async () => {
    // Right after a command, bash spends a second expanding PS1 while it owns the terminal. A run
    // started then must wait for the prompt, so its own command really runs.
    await sendKeys("it", ["true", "Enter"]);
    await sleep(100);

    const { body, elapsed } = await run("it", "sleep 1; echo late");

    expect(body.timedOut).toBe(false);
    expect(elapsed).toBeGreaterThanOrEqual(900);
    expect(lines(body.text)).toContain("late");
  }, 70_000);

  it("refuses to type into a script waiting on read, though tmux names it a shell", async () => {
    await sendKeys("plain", ["sh -c 'read x'", "Enter"]);
    // Wait until the script owns the terminal, while tmux still names a shell as the command.
    const { stdout: paneText } = await testTmux(["display-message", "-p", "-t", "plain", "#{pane_pid}\t#{pane_tty}"]);
    const [pidText = "", tty = ""] = paneText.trim().split("\t");
    const pid = Number(pidText);
    let scriptRunning = false;
    for (const deadline = Date.now() + 5_000; Date.now() < deadline && !scriptRunning; await sleep(50)) {
      const state = terminalState(parseProcesses((await execPs(PROCESS_LIST_ARGS)).stdout), pid, tty.replace(/^\/dev\//, ""));
      const { stdout: command } = await testTmux(["display-message", "-p", "-t", "plain", "#{pane_current_command}"]);
      scriptRunning = state !== undefined && state.foreground !== pid && shellName(command.trim()) !== undefined;
    }
    expect(scriptRunning).toBe(true);

    const { result } = await run("plain", "echo typed");

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("busy");
    await sendKeys("plain", ["C-c"]);
  }, 70_000);

  async function screenOf(target: string) {
    return (await testTmux(["capture-pane", "-p", "-t", target])).stdout;
  }

  it("refuses a pane whose shell runs a program without job control, though tmux names it bash", async () => {
    await sendKeys("nojc", ["set +m", "Enter"]);
    await sleep(300);
    await sendKeys("nojc", ["cat", "Enter"]);
    await sleep(500);
    const { stdout: command } = await testTmux(["display-message", "-p", "-t", "nojc", "#{pane_current_command}"]);
    expect(shellName(command.trim())).toBe("bash");

    const { result } = await run("nojc", "echo typed-into-cat");

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("busy running cat");
    expect(await screenOf("nojc")).not.toContain("typed-into-cat");
    await sendKeys("nojc", ["C-d"]);
  }, 70_000);

  it("refuses a pane whose own process is sh -c running python3 (or cat), and one waiting on read", async () => {
    await sleep(500);
    for (const target of ["py", "readx"]) {
      const { stdout: command } = await testTmux(["display-message", "-p", "-t", target, "#{pane_current_command}"]);
      expect(shellName(command.trim()), target).toBeDefined();

      const { result } = await run(target, "print('INJECTED')");

      expect(result.isError, target).toBe(true);
      expect(JSON.stringify(result.content), target).toContain("busy");
      expect(await screenOf(target), target).not.toContain("INJECTED");
    }
  }, 70_000);

  it("reads an ordinary pane's shell as reading its terminal", async () => {
    const { stdout } = await testTmux(["display-message", "-p", "-t", "plain", "#{pane_pid}\t#{pane_tty}"]);
    const [pid = "", tty = ""] = stdout.trim().split("\t");
    expect(await readStdin(Number(pid))).toBe(tty);
  }, 70_000);

  it("refuses an interactive shell at its prompt whose standard input is not the terminal", async () => {
    const { stdout } = await testTmux(["display-message", "-p", "-t", "redirected", "#{pane_pid}\t#{pane_current_command}"]);
    const [pid = "", command = ""] = stdout.trim().split("\t");
    expect(shellName(command)).toBe("bash");
    expect(await readStdin(Number(pid))).not.toMatch(/^\/dev\/(tty|pts)/);

    const { result } = await run("redirected", "echo typed-into-fifo-shell");

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("not reading commands from its terminal");
    expect(await screenOf("redirected")).not.toContain("typed-into-fifo-shell");
  }, 70_000);

  it("runs only in exactly named targets, never a session prefix or another session's window", async () => {
    for (const target of ["prod", "b", "producti"]) {
      const { result } = await run(target, "echo fuzzy-ran");
      expect(result.isError, target).toBe(true);
      expect(JSON.stringify(result.content), target).toContain(`No such target: ${target}`);
      const keys = await sendKeys(target, ["echo fuzzy-keys"]);
      expect(keys.isError, target).toBe(true);
    }
    const client = await connect(running!);
    const window = await client.callTool({ name: "host_new_window", arguments: { session: "prod" } });
    expect(window.isError).toBe(true);
    const capture = await client.callTool({ name: "host_capture_pane", arguments: { target: "prod" } });
    expect(capture.isError).toBe(true);
    await client.close();
    for (const target of ["production", "production:b"]) expect(await screenOf(target)).not.toContain("fuzzy");

    const { body } = await run("production:b", "echo exact-ran");
    expect(lines(body.text)).toContain("exact-ran");
    expect(await screenOf("production:0")).not.toContain("exact-ran");
  }, 70_000);
});
