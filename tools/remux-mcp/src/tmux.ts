import { execFile } from "node:child_process";

/** Runs tmux with `args` (never through a shell) and reports its stdout and exit code. */
export type TmuxExec = (args: string[]) => Promise<{ stdout: string; code: number }>;

/** Exit code reported when the tmux binary cannot be found, as a shell would. */
export const TMUX_NOT_FOUND = 127;

const EXEC_TIMEOUT_MS = 10_000;
const EXEC_MAX_BUFFER = 8 * 1024 * 1024;

/** Runs `file` with `args` through execFile (never a shell); a missing binary reports `TMUX_NOT_FOUND`. */
function execCapture(file: string): TmuxExec {
  return (args) =>
    new Promise((resolve) => {
      execFile(
        file,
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
}

/** The production `TmuxExec`: `execFile("tmux", args)` against the default server. */
export const execTmux: TmuxExec = execCapture("tmux");

/** Runs `ps` with `args`, the same way. */
export type ProcessExec = TmuxExec;
export const execPs: ProcessExec = execCapture("ps");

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

/** Constant format: tab-separated, with the command last so a name holding a tab cannot shift fields. */
export const PANE_FORMAT =
  "#{pane_id}\t#{pane_pid}\t#{pane_in_mode}\t#{cursor_x}\t#{cursor_y}\t#{history_size}\t#{pane_current_command}";

export function paneInfoArgs(target: string): string[] {
  return ["display-message", "-p", "-t", target, PANE_FORMAT];
}

export interface PaneInfo {
  /** The pane's unique id (`%3`), which stays put when windows or panes move. */
  id: string;
  /** The pid of the pane's own process, normally its shell. */
  pid: number;
  /** True in copy mode or another mode, where keys go to the mode rather than the program. */
  inMode: boolean;
  cursorX: number;
  /** The cursor's row on the visible screen (0 is the top). */
  cursorY: number;
  /** Lines scrolled off into history; with `cursorY`, how far output has advanced. */
  historySize: number;
  /** The foreground process's name. */
  command: string;
}

export function parsePaneInfo(stdout: string): PaneInfo | undefined {
  const fields = stdout.replace(/\r?\n$/, "").split("\t");
  if (fields.length < 7) return undefined;
  const [id, ...rest] = fields as [string, ...string[]];
  const numbers = rest.slice(0, 5);
  if (!/^%\d+$/.test(id) || !numbers.every((value) => /^\d+$/.test(value))) return undefined;
  const [pid, inMode, cursorX, cursorY, historySize] = numbers.map(Number) as [number, number, number, number, number];
  return { id, pid, inMode: inMode !== 0, cursorX, cursorY, historySize, command: fields.slice(6).join("\t") };
}

/** Captures just the visible row `row`, the line the cursor is on. */
export function cursorLineArgs(target: string, row: number): string[] {
  return ["capture-pane", "-p", "-t", target, "-S", String(row), "-E", String(row)];
}

/** `ps` arguments for the foreground process group of the terminal `pid` is attached to. */
export function foregroundGroupArgs(pid: number): string[] {
  return ["-o", "tpgid=", "-p", String(pid)];
}

export function parseForegroundGroup(stdout: string): number | undefined {
  const value = stdout.trim();
  return /^\d+$/.test(value) ? Number(value) : undefined;
}

const SHELLS = new Set(["sh", "bash", "zsh", "fish", "dash", "ksh"]);

/** The shell `command` names (`-zsh` and `/bin/zsh` are `zsh`), or undefined when it is not a shell. */
export function shellName(command: string): string | undefined {
  const name = command.replace(/^-/, "").split("/").at(-1) ?? "";
  return SHELLS.has(name) ? name : undefined;
}

export const NEW_WINDOW_FORMAT = "#{session_name}:#{window_index}";

export function newWindowArgs(session: string, name?: string): string[] {
  // -d: open it without switching attached clients to it.
  const args = ["new-window", "-d", "-P", "-F", NEW_WINDOW_FORMAT, "-t", session];
  return name === undefined ? args : [...args, "-n", name];
}
