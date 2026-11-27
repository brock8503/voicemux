import { afterEach, describe, expect, it } from "vitest";
import { connect, fakeTmux, start, structured, type Running } from "./helpers.js";

type Sessions = { sessions: { name: string; windows: number; attached: boolean }[]; note?: string };

describe("host_list_sessions", () => {
  let running: Running;
  afterEach(() => running.close());

  it("runs list-sessions with a tab-separated format and parses each line", async () => {
    const tmux = fakeTmux(() => ({ stdout: "main\t3\t1\nwork stuff\t1\t0\nbuild\t12\t2\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_list_sessions", arguments: {} });

    expect(tmux.calls).toEqual([["list-sessions", "-F", "#{session_name}\t#{session_windows}\t#{session_attached}"]]);
    expect(result.isError).toBeFalsy();
    expect(structured<Sessions>(result)).toEqual({
      sessions: [
        { name: "main", windows: 3, attached: true },
        { name: "work stuff", windows: 1, attached: false },
        { name: "build", windows: 12, attached: true },
      ],
    });
    const text = (result.content as { type: string; text: string }[])[0]!;
    expect(JSON.parse(text.text)).toEqual(structured(result));
    await client.close();
  });

  it("skips lines it cannot parse", async () => {
    const tmux = fakeTmux(() => ({ stdout: "ok\t1\t0\nbroken line\n\nalso\tx\t0\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_list_sessions", arguments: {} });

    expect(structured<Sessions>(result).sessions).toEqual([{ name: "ok", windows: 1, attached: false }]);
    await client.close();
  });

  it("redacts secrets in session names", async () => {
    const tmux = fakeTmux(() => ({ stdout: "GITHUB_TOKEN=abc123xyz\t1\t0\n", code: 0 }));
    running = await start(tmux.exec);
    const client = await connect(running);

    const result = await client.callTool({ name: "host_list_sessions", arguments: {} });

    expect(structured<Sessions>(result).sessions[0]!.name).toBe("GITHUB_TOKEN=[redacted]");
    await client.close();
  });
});
