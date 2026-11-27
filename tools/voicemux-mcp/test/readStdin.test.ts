import { spawn } from "node:child_process";
import { closeSync, mkdtempSync, openSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, describe, expect, it } from "vitest";
import { readStdin } from "../src/tmux.js";

/** The real `readStdin` against real processes: `/proc` on Linux, `lsof` on macOS. */
describe("readStdin", () => {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "voicemux-mcp-stdin-")));
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  async function stdinOfSleep(stdin: "pipe" | number): Promise<string | undefined> {
    const child = spawn("sleep", ["30"], { stdio: [stdin, "ignore", "ignore"] });
    try {
      await new Promise((resolve) => child.once("spawn", resolve));
      return await readStdin(child.pid!);
    } finally {
      child.kill();
    }
  }

  it("names the file a process reads as standard input", async () => {
    const script = join(dir, "script.sh");
    writeFileSync(script, "echo hi\n");
    const fd = openSync(script, "r");
    try {
      expect(await stdinOfSleep(fd)).toBe(script);
    } finally {
      closeSync(fd);
    }
  });

  it("names a pipe as something other than a terminal", async () => {
    const name = await stdinOfSleep("pipe");
    expect(name).toBeDefined();
    expect(name).not.toMatch(/^\/dev\/(tty|pts)/);
  });

  it("is undefined for a process that does not exist or a pid that is not one", async () => {
    expect(await readStdin(2 ** 22 + 12345)).toBeUndefined();
    expect(await readStdin(0)).toBeUndefined();
    expect(await readStdin(-1)).toBeUndefined();
  });
});
