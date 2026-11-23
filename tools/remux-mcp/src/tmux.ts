import { execFile } from "node:child_process";

/** Runs tmux with `args` (never through a shell) and reports its stdout and exit code. */
export type TmuxExec = (args: string[]) => Promise<{ stdout: string; code: number }>;

/** Exit code reported when the tmux binary cannot be found, as a shell would. */
export const TMUX_NOT_FOUND = 127;

const EXEC_TIMEOUT_MS = 10_000;
const EXEC_MAX_BUFFER = 8 * 1024 * 1024;

/** The production `TmuxExec`: `execFile("tmux", args)` against the default server. */
export const execTmux: TmuxExec = (args) =>
  new Promise((resolve) => {
    execFile(
      "tmux",
      args,
      { encoding: "utf8", timeout: EXEC_TIMEOUT_MS, maxBuffer: EXEC_MAX_BUFFER, windowsHide: true },
      (error, stdout) => {
        if (!error) return resolve({ stdout, code: 0 });
        const code = (error as NodeJS.ErrnoException).code;
        if (code === "ENOENT") return resolve({ stdout: "", code: TMUX_NOT_FOUND });
        resolve({ stdout: stdout ?? "", code: typeof code === "number" ? code : 1 });
      },
    );
  });

export interface Session {
  name: string;
  windows: number;
  attached: boolean;
}

export const LIST_SESSIONS_ARGS = ["list-sessions", "-F", "#{session_name}\t#{session_windows}\t#{session_attached}"];

/** Parses `list-sessions` output in the `LIST_SESSIONS_ARGS` format, skipping lines it cannot read. */
export function parseSessions(stdout: string): Session[] {
  const sessions: Session[] = [];
  for (const line of stdout.split("\n")) {
    const fields = line.split("\t");
    if (fields.length !== 3) continue;
    const [name, windows, attached] = fields as [string, string, string];
    if (!name || !/^\d+$/.test(windows) || !/^\d+$/.test(attached)) continue;
    sessions.push({ name, windows: Number(windows), attached: Number(attached) > 0 });
  }
  return sessions;
}

export const DEFAULT_CAPTURE_LINES = 60;
export const MAX_CAPTURE_LINES = 2000;
export const MAX_CAPTURE_BYTES = 4096;

export function capturePaneArgs(target: string, lines: number): string[] {
  return ["capture-pane", "-p", "-J", "-t", target, "-S", `-${lines}`];
}

const isBlank = (line: string) => line.length > 0 && /^[ \t]+$/.test(line);

/**
 * A port of `TmuxPaneCapture.trimmed` (plan 03): drops trailing blank lines (empty, or only spaces
 * and tabs, which `-J` keeps), keeps the last `lines` lines (`capture-pane -S -N` returns N
 * scrollback lines plus the whole visible screen), then keeps the last `maxBytes` UTF-8 bytes,
 * starting on a line boundary (or, in a single over-long line, on a character boundary).
 */
export function trimCapture(
  text: string,
  lines: number,
  maxBytes: number = MAX_CAPTURE_BYTES,
): { text: string; truncated: boolean } {
  let rows = text.split(/\r?\n/);
  while (rows.length > 0 && (rows.at(-1) === "" || isBlank(rows.at(-1)!))) rows.pop();
  const droppedRows = rows.length > lines;
  if (droppedRows) rows = rows.slice(-Math.max(lines, 0));
  const body = rows.join("\n");
  const bytes = Buffer.from(body, "utf8");
  if (bytes.length <= maxBytes) return { text: body, truncated: droppedRows };

  let start = bytes.length - maxBytes;
  if (bytes[start - 1] !== 0x0a) {
    const newline = bytes.indexOf(0x0a, start);
    if (newline !== -1) {
      start = newline + 1;
    } else {
      while (start < bytes.length && (bytes[start]! & 0xc0) === 0x80) start += 1;
    }
  }
  return { text: bytes.subarray(start).toString("utf8"), truncated: true };
}

/** Key names `host_send_keys` sends as keys; every other item is typed as literal text. */
const NAMED_KEYS = new Set([
  "Enter", "Escape", "Tab", "BSpace", "Space",
  "Up", "Down", "Left", "Right", "Home", "End",
  "PageUp", "PPage", "PageDown", "NPage",
]);
const MODIFIED_KEY = /^(?:C-[a-z]|M-[A-Za-z]|F(?:[1-9]|1[0-2]))$/;

export function isKeyName(item: string): boolean {
  return NAMED_KEYS.has(item) || MODIFIED_KEY.test(item);
}

/**
 * One `send-keys` call for one item: a key name as a key, anything else as literal text (`-l`).
 * The item always follows `--`, so tmux never reads it as an option.
 */
export function sendKeyArgs(target: string, item: string): string[] {
  return isKeyName(item) ? ["send-keys", "-t", target, "--", item] : sendTextArgs(target, item);
}

/** `send-keys -l`: types `text` literally, even when it spells a key name. */
export function sendTextArgs(target: string, text: string): string[] {
  return ["send-keys", "-t", target, "-l", "--", text];
}

export function currentCommandArgs(target: string): string[] {
  return ["display-message", "-p", "-t", target, "#{pane_current_command}"];
}

const SHELLS = new Set(["sh", "bash", "zsh", "fish", "dash", "ksh"]);

/** The shell `command` names (`-zsh` and `/bin/zsh` are `zsh`), or undefined when it is not a shell. */
export function shellName(command: string): string | undefined {
  const name = command.replace(/^-/, "").split("/").at(-1) ?? "";
  return SHELLS.has(name) ? name : undefined;
}

export const NEW_WINDOW_FORMAT = "#{session_name}:#{window_index}";

export function newWindowArgs(session: string, name?: string): string[] {
  const args = ["new-window", "-P", "-F", NEW_WINDOW_FORMAT, "-t", session];
  return name === undefined ? args : [...args, "-n", name];
}
