import { afterEach, describe, expect, it } from "vitest";
import { isKeyName, newWindowArgs, sendKeyArgs, shellName } from "../src/tmux.js";
import { hasControlCharacters, isValidWindowName } from "../src/validate.js";
import { connect, fakeTmux, start, structured, type Running } from "./helpers.js";

type Run = { target: string; text: string; truncated: boolean; timedOut: boolean };

const hostileTargets = ["foo; rm -rf ~", "$(whoami)", "`id`", "a b", "a\nb", "", "x".repeat(65)];
const fastWait = { timeoutMs: 200, pollMs: 5, settleMs: 0 };

describe("key arguments", () => {
  it("sends a tmux key name as a key after --", () => {
    expect(sendKeyArgs("main:1.0", "Enter")).toEqual(["send-keys", "-t", "main:1.0", "--", "Enter"]);
    expect(sendKeyArgs("%3", "C-c")).toEqual(["send-keys", "-t", "%3", "--", "C-c"]);
  });

  it("sends anything else as literal text with -l after --", () => {
    expect(sendKeyArgs("main", "ls -la")).toEqual(["send-keys", "-t", "main", "-l", "--", "ls -la"]);
    expect(sendKeyArgs("main", "foo; rm -rf ~")).toEqual(["send-keys", "-t", "main", "-l", "--", "foo; rm -rf ~"]);
    expect(sendKeyArgs("main", "-t other")).toEqual(["send-keys", "-t", "main", "-l", "--", "-t other"]);
  });

  it("knows the allowlisted key names and nothing else", () => {
    const keys = ["Enter", "Escape", "Tab", "BSpace", "Up", "Down", "Left", "Right", "Home", "End"];
    for (const key of [...keys, "PageUp", "PPage", "PageDown", "NPage", "C-a", "C-z", "M-x", "M-Q", "F1", "F12", "Space"]) {
      expect(isKeyName(key), key).toBe(true);
    }
    for (const key of ["enter", "C-1", "C-aa", "M-1", "F0", "F13", "C-M-x", "S-Up", "KP0", "ls", ""]) {
      expect(isKeyName(key), key).toBe(false);
    }
  });

  it("flags every C0 control and DEL", () => {
    for (const text of ["a\nb", "a\tb", "a\rb", "\u001b[A", "\u0000", "\u007f"]) {
      expect(hasControlCharacters(text), JSON.stringify(text)).toBe(true);
    }
    expect(hasControlCharacters("echo 'hi' | wc -c; é")).toBe(false);
  });
});

describe("window names", () => {
  it("accepts ordinary names and rejects leading dashes, controls and long names", () => {
    for (const name of ["build", "my window", "logs-2", "x".repeat(64)]) expect(isValidWindowName(name), name).toBe(true);
    for (const name of ["", "-d", "a\nb", "a\u001bb", "x".repeat(65)]) {
      expect(isValidWindowName(name), JSON.stringify(name)).toBe(false);
    }
  });

  it("builds new-window arguments with and without a name", () => {
    expect(newWindowArgs("main")).toEqual(["new-window", "-P", "-F", "#{session_name}:#{window_index}", "-t", "main"]);
    expect(newWindowArgs("main", "logs")).toEqual([
      "new-window", "-P", "-F", "#{session_name}:#{window_index}", "-t", "main", "-n", "logs",
    ]);
  });
});

describe("shellName", () => {
  it("normalizes login shells and paths", () => {
    expect(shellName("-zsh")).toBe("zsh");
    expect(shellName("/bin/bash")).toBe("bash");
    expect(shellName("fish")).toBe("fish");
    expect(shellName("vim")).toBeUndefined();
    expect(shellName("")).toBeUndefined();
  });
});

describe("host_send_keys", () => {
  let running: Running;
  afterEach(() => running.close());

  it("sends each item in order, keys as keys and text literally", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({
      name: "host_send_keys",
      arguments: { target: "main:1", keys: ["git status", "Enter", "C-c"] },
    });

    expect(result.isError).toBeFalsy();
    expect(structured(result)).toEqual({ ok: true });
    expect(tmux.calls).toEqual([
      ["send-keys", "-t", "main:1", "-l", "--", "git status"],
      ["send-keys", "-t", "main:1", "--", "Enter"],
      ["send-keys", "-t", "main:1", "--", "C-c"],
    ]);
    await client.close();
  });

  it("rejects hostile targets, control characters and oversized input without running tmux", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const cases: unknown[] = [
      ...hostileTargets.map((target) => ({ target, keys: ["ls"] })),
      { target: "main", keys: ["ls\n"] },
      { target: "main", keys: ["a\tb"] },
      { target: "main", keys: ["\u001b[2J"] },
      { target: "main", keys: [""] },
      { target: "main", keys: [] },
      { target: "main", keys: Array.from({ length: 65 }, () => "a") },
      { target: "main", keys: ["x".repeat(4097)] },
    ];
    for (const args of cases) {
      const result = await client.callTool({ name: "host_send_keys", arguments: args as Record<string, unknown> });
      expect(result.isError, JSON.stringify(args).slice(0, 80)).toBe(true);
    }
    expect(tmux.calls).toEqual([]);
    await client.close();
  });

  it("accepts the bounds exactly", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const many = await client.callTool({
      name: "host_send_keys",
      arguments: { target: "main", keys: Array.from({ length: 64 }, () => "a") },
    });
    const long = await client.callTool({ name: "host_send_keys", arguments: { target: "main", keys: ["x".repeat(4096)] } });

    expect(many.isError).toBeFalsy();
    expect(long.isError).toBeFalsy();
    expect(tmux.calls).toHaveLength(65);
    await client.close();
  });

  it("stops and reports an error when tmux fails", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 1 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_send_keys", arguments: { target: "gone", keys: ["a", "Enter"] } });

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("gone");
    expect(tmux.calls).toHaveLength(1);
    await client.close();
  });
});

describe("host_run", () => {
  let running: Running;
  afterEach(() => running.close());

  /** A pane whose current command is `before` until Enter is sent, then follows `after` per poll. */
  function pane(before: string, after: string[], capture: string) {
    let polls = 0;
    let entered = false;
    return fakeTmux((args) => {
      if (args[0] === "display-message") {
        if (!entered) return { stdout: `${before}\n`, code: 0 };
        const current = after[Math.min(polls, after.length - 1)]!;
        polls += 1;
        return { stdout: `${current}\n`, code: 0 };
      }
      if (args[0] === "send-keys" && args.at(-1) === "Enter") entered = true;
      if (args[0] === "capture-pane") return { stdout: capture, code: 0 };
      return { stdout: "", code: 0 };
    });
  }

  it("types the command, presses Enter, waits for the shell, then captures", async () => {
    const tmux = pane("zsh", ["make", "make", "zsh"], "$ make\nbuilt\n$\n");
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_run", arguments: { target: "main:1.0", command: "make" } });

    expect(result.isError).toBeFalsy();
    expect(structured<Run>(result)).toEqual({ target: "main:1.0", text: "$ make\nbuilt\n$", truncated: false, timedOut: false });
    const display = ["display-message", "-p", "-t", "main:1.0", "#{pane_current_command}"];
    expect(tmux.calls).toEqual([
      display,
      ["send-keys", "-t", "main:1.0", "-l", "--", "make"],
      ["send-keys", "-t", "main:1.0", "--", "Enter"],
      display,
      display,
      display,
      ["capture-pane", "-p", "-J", "-t", "main:1.0", "-S", "-60"],
    ]);
    await client.close();
  });

  it("treats a login shell name as the shell", async () => {
    const tmux = pane("-bash", ["-bash"], "$ echo hi\nhi\n");
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_run", arguments: { target: "main", command: "echo hi" } });

    expect(structured<Run>(result).timedOut).toBe(false);
    expect(structured<Run>(result).text).toBe("$ echo hi\nhi");
    await client.close();
  });

  it("reports timedOut and still captures when the command outlives the wait", async () => {
    const tmux = pane("bash", ["sleep"], "$ sleep 999\n");
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_run", arguments: { target: "main", command: "sleep 999" } });

    expect(result.isError).toBeFalsy();
    expect(structured<Run>(result)).toEqual({ target: "main", text: "$ sleep 999", truncated: false, timedOut: true });
    await client.close();
  });

  it("redacts the capture", async () => {
    const tmux = pane("zsh", ["zsh"], "$ env\nGITHUB_TOKEN=abc123xyz\n");
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_run", arguments: { target: "main", command: "env" } });

    expect(structured<Run>(result).text).toBe("$ env\nGITHUB_TOKEN=[redacted]");
    await client.close();
  });

  it("refuses to type into a pane that is not at a shell", async () => {
    const tmux = pane("vim", ["vim"], "");
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_run", arguments: { target: "main", command: "ls" } });

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("vim");
    expect(tmux.calls.filter((call) => call[0] === "send-keys")).toEqual([]);
    await client.close();
  });

  it("reports an error when the pane does not exist", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 1 }));
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const result = await client.callTool({ name: "host_run", arguments: { target: "nope", command: "ls" } });

    expect(result.isError).toBe(true);
    expect(tmux.calls).toHaveLength(1);
    await client.close();
  });

  it("rejects hostile targets, control characters and oversized commands without running tmux", async () => {
    const tmux = fakeTmux(() => ({ stdout: "zsh\n", code: 0 }));
    running = await start(tmux.exec, { runWait: fastWait });
    const client = await connect(running);

    const cases = [
      ...hostileTargets.map((target) => ({ target, command: "ls" })),
      { target: "main", command: "ls\nrm -rf ~" },
      { target: "main", command: "ls\r" },
      { target: "main", command: "\u0003" },
      { target: "main", command: "" },
      { target: "main", command: "x".repeat(4097) },
    ];
    for (const args of cases) {
      const result = await client.callTool({ name: "host_run", arguments: args });
      expect(result.isError, JSON.stringify(args).slice(0, 80)).toBe(true);
    }
    expect(tmux.calls).toEqual([]);
    await client.close();
  });
});

describe("host_new_window", () => {
  let running: Running;
  afterEach(() => running.close());

  it("creates a window and returns it as session:index", async () => {
    const tmux = fakeTmux(() => ({ stdout: "main:4\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const unnamed = await client.callTool({ name: "host_new_window", arguments: { session: "main" } });
    const named = await client.callTool({ name: "host_new_window", arguments: { session: "main", name: "logs" } });

    expect(structured(unnamed)).toEqual({ window: "main:4" });
    expect(structured(named)).toEqual({ window: "main:4" });
    expect(tmux.calls).toEqual([newWindowArgs("main"), newWindowArgs("main", "logs")]);
    await client.close();
  });

  it("rejects hostile sessions and names without running tmux", async () => {
    const tmux = fakeTmux(() => ({ stdout: "main:4\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const cases: Record<string, unknown>[] = [
      ...hostileTargets.map((session) => ({ session })),
      { session: "main", name: "-d" },
      { session: "main", name: "a\nb" },
      { session: "main", name: "" },
      { session: "main", name: "x".repeat(65) },
    ];
    for (const args of cases) {
      const result = await client.callTool({ name: "host_new_window", arguments: args });
      expect(result.isError, JSON.stringify(args)).toBe(true);
    }
    expect(tmux.calls).toEqual([]);
    await client.close();
  });

  it("reports an error when tmux fails", async () => {
    const tmux = fakeTmux(() => ({ stdout: "", code: 1 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_new_window", arguments: { session: "nope" } });

    expect(result.isError).toBe(true);
    expect(JSON.stringify(result.content)).toContain("nope");
    await client.close();
  });
});
