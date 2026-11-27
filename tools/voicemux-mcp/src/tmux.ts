import { execFile } from "node:child_process";
import { readlink } from "node:fs/promises";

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

/** Names what process `pid` has open as standard input (`/dev/ttys004`), or undefined when unknown. */
export type StdinReader = (pid: number) => Promise<string | undefined>;

const execLsof = execCapture("lsof");

/**
 * The production `StdinReader`. Linux reads the `/proc/<pid>/fd/0` link; elsewhere (macOS) it asks
 * `lsof -a -p <pid> -d 0 -Fn`, whose `n` field names the file. Both see only processes of the same
 * user, which the pane's shell is. Anything it cannot read is undefined, and `host_run` refuses then.
 */
export const readStdin: StdinReader = async (pid) => {
  if (!Number.isInteger(pid) || pid <= 0) return undefined;
  if (process.platform === "linux") {
    try {
      return await readlink(`/proc/${pid}/fd/0`);
    } catch {
      return undefined;
    }
  }
  const { stdout, code } = await execLsof(["-a", "-p", String(pid), "-d", "0", "-Fn", "-w", "-n", "-P"]);
  if (code !== 0) return undefined;
  const name = stdout.split("\n").find((line) => line.startsWith("n"));
  return name === undefined || name.length < 2 ? undefined : name.slice(1);
};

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

/**
 * Key names `host_send_keys` sends as keys; every other item is typed as literal text. The app's
 * approval card keeps a copy (`AgentHostKeys` in VoiceMuxApp/Sources/Agent/Tools/AgentApprovalCenter.swift)
 * to show keys apart from text; both pass `test/key-name-vectors.json`, so change them together.
 */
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
  "#{pane_id}\t#{pane_pid}\t#{pane_in_mode}\t#{cursor_x}\t#{cursor_y}\t#{history_size}\t#{pane_tty}\t" +
  "#{pane_current_command}";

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
  /** The pane's terminal as `ps` names it (`ttys004`, `pts/3`): `#{pane_tty}` without `/dev/`. */
  tty: string;
  /** The foreground process's name. */
  command: string;
}

export function parsePaneInfo(stdout: string): PaneInfo | undefined {
  const fields = stdout.replace(/\r?\n$/, "").split("\t");
  if (fields.length < 8) return undefined;
  const [id, ...rest] = fields as [string, ...string[]];
  const numbers = rest.slice(0, 5);
  if (!/^%\d+$/.test(id) || !numbers.every((value) => /^\d+$/.test(value))) return undefined;
  const [pid, inMode, cursorX, cursorY, historySize] = numbers.map(Number) as [number, number, number, number, number];
  const tty = fields[6]!.replace(/^\/dev\//, "");
  if (tty === "") return undefined;
  return { id, pid, inMode: inMode !== 0, cursorX, cursorY, historySize, tty, command: fields.slice(7).join("\t") };
}

/** Captures just the visible row `row`, the line the cursor is on. */
export function cursorLineArgs(target: string, row: number): string[] {
  return ["capture-pane", "-p", "-t", target, "-S", String(row), "-E", String(row)];
}

/**
 * `ps` arguments listing every process with its process group, its terminal's foreground group,
 * its terminal and its command line (last, as it may hold spaces). Portable across macOS and Linux.
 */
export const PROCESS_LIST_ARGS = ["-A", "-o", "pid=,pgid=,tpgid=,tty=,args="];

export interface ProcessRow {
  pid: number;
  pgid: number;
  /** The foreground process group of the process's terminal (0 or -1 without one). */
  tpgid: number;
  /** The controlling terminal as `ps` names it (`ttys004`, `pts/3`, `??` or `?` for none). */
  tty: string;
  args: string;
}

/** Parses `PROCESS_LIST_ARGS` output, skipping lines it cannot read. */
export function parseProcesses(stdout: string): ProcessRow[] {
  const rows: ProcessRow[] = [];
  for (const line of stdout.split("\n")) {
    const match = /^\s*(\d+)\s+(\d+)\s+(-?\d+)\s+(\S+)(?:\s(.*))?$/.exec(line);
    if (!match) continue;
    const [, pid, pgid, tpgid, tty, args] = match as unknown as [string, string, string, string, string, string?];
    rows.push({ pid: Number(pid), pgid: Number(pgid), tpgid: Number(tpgid), tty, args: (args ?? "").trim() });
  }
  return rows;
}

/** Who owns a pane's terminal, from a `ps` listing. */
export interface TerminalState {
  /** The terminal's foreground process group, as the pane's own process sees it. */
  foreground: number;
  /** Processes on the pane's terminal, other than the pane's own, that are in the foreground group. */
  others: ProcessRow[];
  /** The pane's own process's command line. */
  args: string;
}

/**
 * The terminal state of the pane whose own process is `pid` on terminal `tty`, or undefined when that
 * process is gone. A shell started without job control (`sh -c '...'`) runs its children in its own
 * group, so the group alone matching `pid` does not mean the shell is waiting: `others` lists them.
 */
export function terminalState(processes: ProcessRow[], pid: number, tty: string): TerminalState | undefined {
  const root = processes.find((process) => process.pid === pid);
  if (root === undefined) return undefined;
  const others = processes.filter(
    (process) => process.pid !== pid && process.tty === tty && process.pgid === root.tpgid,
  );
  return { foreground: root.tpgid, others, args: root.args };
}

/** The program a command line runs (`/usr/bin/python3 -q` is `python3`). */
export function programName(args: string): string {
  return args.trim().split(/\s+/)[0]?.split("/").at(-1)?.replace(/^-/, "") ?? "";
}

/**
 * How each shell's options take values. `short` lists the single-letter options that take one (with
 * `-` or `+`); `attached` says whether a value may follow the letter in the same word (`zsh -ovi`),
 * as getopt allows, or always takes the next word (bash and dash read `-ovi -c x` as `-o` with the
 * value `-c`). `long` lists the long options that take a value, as `--name value` or `--name=value`.
 * The `-c` of every shell (fish's included) marks a command string either way.
 *
 * `sh` may be any of dash, bash, zsh or ksh (macOS can point /bin/sh at zsh), which disagree on how
 * values are taken: `sh -ovi script` is `-o vi` and a script to zsh and ksh but an error to bash and
 * dash. So `uncertain` lists, for `sh`, the union of their value-taking options; a command line that
 * uses any of them is never counted as an interactive prompt.
 */
interface ShellOptions {
  short: string;
  attached: boolean;
  long: ReadonlySet<string>;
  uncertain?: { short: string; long: ReadonlySet<string> };
}

const SHELL_OPTIONS: Readonly<Record<string, ShellOptions>> = {
  // bash: -o option, -O shopt; --rcfile/--init-file file. -C is noclobber, a flag.
  bash: { short: "oO", attached: false, long: new Set(["rcfile", "init-file"]) },
  // dash: -o option. -C is noclobber, a flag.
  dash: { short: "o", attached: false, long: new Set() },
  sh: {
    short: "",
    attached: false,
    long: new Set(),
    uncertain: { short: "oOR", long: new Set(["rcfile", "init-file", "emulate"]) },
  },
  // zsh: -o option; --emulate mode. -C is noclobber, a flag.
  zsh: { short: "o", attached: true, long: new Set(["emulate"]) },
  // ksh: -o option, -R file (cross reference). -C is noclobber, a flag.
  ksh: { short: "oR", attached: true, long: new Set() },
  // fish: -C init command, -d debug categories, -o debug file, -p profile file, -f features.
  fish: {
    short: "Cdopf",
    attached: true,
    long: new Set(["init-command", "debug", "debug-output", "profile", "profile-startup", "features"]),
  },
};

/** The shells `shellName` and `host_run` know. */
const SHELLS = new Set(Object.keys(SHELL_OPTIONS));

/**
 * Whether a shell's command line `args` starts it as a shell reading commands from the terminal:
 * with neither a command string nor a script operand (`-s` reads commands from standard input, so
 * its operands do not count). `-i` changes neither: `bash -i script.sh` still reads the script, and
 * `bash -i` with no operand counts anyway. A `-c` or `--command` anywhere, also inside combined
 * flags (`bash -ic '...'`), means a command string, never an interactive shell. `sh -c 'read x'`
 * and `bash deploy.sh` are scripts: their prompt is the script's, not the shell's. Value-taking
 * options follow `SHELL_OPTIONS`, so `sh -C script` is a script while `fish -C 'set x 1'` is not.
 * A program that is not a known shell never counts. The words are split on spaces, which is enough
 * to see the options. Whether standard input is the terminal (`sh < script`) is not visible here;
 * `host_run` checks that separately with `readStdin`.
 */
export function isInteractiveShell(args: string): boolean {
  const options = SHELL_OPTIONS[programName(args)];
  if (options === undefined) return false;
  const words = args.trim().split(/\s+/).slice(1);
  let command = false;
  let stdin = false;
  let operand = false;
  for (let i = 0; i < words.length; i += 1) {
    const word = words[i]!;
    if (word === "--" || word === "-") {
      operand = i + 1 < words.length;
      break;
    }
    if (word.startsWith("--")) {
      const name = word.slice(2).split("=")[0]!;
      if (options.uncertain?.long.has(name)) return false;
      if (name === "command") command = true;
      if (options.long.has(name) && !word.includes("=")) i += 1;
      continue;
    }
    if (word.length > 1 && (word.startsWith("-") || word.startsWith("+"))) {
      const minus = word.startsWith("-");
      const flags = word.slice(1);
      for (let j = 0; j < flags.length; j += 1) {
        const flag = flags[j]!;
        if (options.uncertain?.short.includes(flag)) return false;
        if (minus && flag === "c") command = true;
        if (minus && flag === "s") stdin = true;
        if (options.short.includes(flag)) {
          // The rest of the word is the value where the shell allows it; otherwise the next word.
          if (options.attached && j + 1 < flags.length) break;
          i += 1;
        }
      }
      continue;
    }
    operand = true;
    break;
  }
  return !command && (stdin || !operand);
}

/** Constant format for `list-panes -a`: every pane with where it sits. tmux escapes tabs in names. */
export const PANE_LIST_FORMAT = [
  "#{pane_id}", "#{pane_index}", "#{pane_active}",
  "#{window_id}", "#{window_index}", "#{window_active}",
  "#{session_id}", "#{session_name}", "#{window_name}",
].join("\t");

export const LIST_PANES_ARGS = ["list-panes", "-a", "-F", PANE_LIST_FORMAT];

export interface PaneRow {
  paneId: string;
  paneIndex: number;
  paneActive: boolean;
  windowId: string;
  windowIndex: number;
  windowActive: boolean;
  sessionId: string;
  sessionName: string;
  windowName: string;
}

/** Parses `LIST_PANES_ARGS` output, skipping lines it cannot read. */
export function parsePaneRows(stdout: string): PaneRow[] {
  const rows: PaneRow[] = [];
  for (const line of stdout.split("\n")) {
    const fields = line.split("\t");
    if (fields.length !== 9) continue;
    const [paneId, paneIndex, paneActive, windowId, windowIndex, windowActive, sessionId, sessionName, windowName] =
      fields as [string, string, string, string, string, string, string, string, string];
    if (!/^%\d+$/.test(paneId) || !/^@\d+$/.test(windowId) || !/^\$\d+$/.test(sessionId)) continue;
    if (![paneIndex, paneActive, windowIndex, windowActive].every((value) => /^\d+$/.test(value))) continue;
    rows.push({
      paneId,
      paneIndex: Number(paneIndex),
      paneActive: paneActive !== "0",
      windowId,
      windowIndex: Number(windowIndex),
      windowActive: windowActive !== "0",
      sessionId,
      sessionName,
      windowName,
    });
  }
  return rows;
}

/** A target matched nothing (`undefined`), more than one window (`"ambiguous"`), or one pane. */
export type Resolved = PaneRow | "ambiguous" | undefined;

/** The one pane in `rows` (a pane may be listed once per session in a session group), or undefined. */
function onePane(rows: PaneRow[]): PaneRow | undefined {
  return new Set(rows.map((row) => row.paneId)).size === 1 ? rows[0] : undefined;
}

/** The pane `pane` (an index, or "" for the active one) of a window's rows. */
function paneOf(windowRows: PaneRow[], pane: string): PaneRow | undefined {
  if (pane === "") return onePane(windowRows.filter((row) => row.paneActive));
  return onePane(windowRows.filter((row) => row.paneIndex === Number(pane)));
}

/**
 * The rows of the session `spec` names exactly: a session id (`$1`) or the whole session name.
 * Never a prefix or pattern, as tmux's own `-t` lookup would try.
 */
export function sessionRows(rows: PaneRow[], spec: string): PaneRow[] | undefined {
  if (spec === "") return undefined;
  const found = rows.filter((row) => (/^\$\d+$/.test(spec) ? row.sessionId === spec : row.sessionName === spec));
  return found.length > 0 ? found : undefined;
}

/** The active pane of the session `spec` names exactly, or undefined. */
export function resolveSession(rows: PaneRow[], spec: string): PaneRow | undefined {
  const session = sessionRows(rows, spec);
  return session && onePane(session.filter((row) => row.windowActive && row.paneActive));
}

/** The rows of the one window in `rows` that `spec` names: "" (active), `@n`, an index, or an exact name. */
function windowRows(rows: PaneRow[], spec: string): PaneRow[] | "ambiguous" | undefined {
  let found: PaneRow[];
  if (spec === "") found = rows.filter((row) => row.windowActive);
  else if (/^@\d+$/.test(spec)) found = rows.filter((row) => row.windowId === spec);
  else {
    found = /^\d+$/.test(spec) ? rows.filter((row) => row.windowIndex === Number(spec)) : [];
    if (found.length === 0) found = rows.filter((row) => row.windowName === spec);
  }
  const windows = new Set(found.map((row) => row.windowId)).size;
  if (windows > 1) return "ambiguous";
  return windows === 1 ? found : undefined;
}

/** The pane `spec` names within one session's rows: `window` or `window.pane`. */
function resolveInSession(rows: PaneRow[], spec: string): Resolved {
  const whole = windowRows(rows, spec);
  if (whole !== undefined) return whole === "ambiguous" ? whole : paneOf(whole, "");
  const dot = spec.lastIndexOf(".");
  if (dot === -1 || !/^\d*$/.test(spec.slice(dot + 1))) return undefined;
  const window = windowRows(rows, spec.slice(0, dot));
  if (window === undefined || window === "ambiguous") return window;
  return paneOf(window, spec.slice(dot + 1));
}

/**
 * The pane `target` names, matched exactly against `list-panes -a` rows: a pane id (`%3`), a window
 * id (`@2`, its active pane), or `session[:window[.pane]]`, where the session is an id or its whole
 * name, the window an id, an index or its whole name, and the pane an index. A target that is a
 * whole session name is that session, even when the name holds a `:`. tmux's own `-t` lookup would
 * also accept a session name prefix or pattern, or a window name in another session; this never does.
 */
export function resolveTarget(rows: PaneRow[], target: string): Resolved {
  if (/^%\d+$/.test(target)) return onePane(rows.filter((row) => row.paneId === target));
  if (/^@\d+$/.test(target)) return paneOf(rows.filter((row) => row.windowId === target), "");
  const whole = sessionRows(rows, target);
  if (whole !== undefined) return resolveSession(rows, target);
  const colon = target.indexOf(":");
  if (colon === -1) return undefined;
  const session = sessionRows(rows, target.slice(0, colon));
  return session && resolveInSession(session, target.slice(colon + 1));
}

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
