const MAX_NOTE = 5000;
const MAX_SCREENSHOT_BYTES = 8 * 1024 * 1024;
const MAX_LOGS_BYTES = 2 * 1024 * 1024;
const MAX_BODY_CHARS = 60000;
const BUILD_PATTERN = /^[0-9A-Za-z._-]{1,32}$/;
const BASE64_PATTERN = /^[A-Za-z0-9+/]*={0,2}$/;
const BRANCH = "screenshots";

// Fixed-window counters per device. They live in this isolate only, which is
// enough to slow down a runaway client.
const windows = new Map();

// Label names already known to exist, so each costs one call per isolate.
const knownLabels = new Set();
const LABEL_COLORS = { testflight: "1d76db", bug: "d73a4a", build: "bfdadc" };

export function resetLabelCache() {
  knownLabels.clear();
}

function json(status, payload, headers = {}) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });
}

function keysMatch(given, expected) {
  const encoder = new TextEncoder();
  const a = encoder.encode(given);
  const b = encoder.encode(expected);
  let diff = a.length ^ b.length;
  for (let i = 0; i < b.length; i++) {
    diff |= (a.length === 0 ? 0 : a[i % a.length]) ^ b[i];
  }
  return diff === 0;
}

function decodedBase64Size(text) {
  if (text.length % 4 !== 0 || !BASE64_PATTERN.test(text)) return null;
  const padding = text.endsWith("==") ? 2 : text.endsWith("=") ? 1 : 0;
  return (text.length / 4) * 3 - padding;
}

function validate(payload) {
  if (typeof payload !== "object" || payload === null) return "body must be an object";
  const { deviceId, note, appVersion, build, device, system, screenshot, logs } = payload;
  if (typeof deviceId !== "string" || deviceId.length < 1 || deviceId.length > 64) {
    return "invalid deviceId";
  }
  if (typeof note !== "string" || note.length > MAX_NOTE) return "invalid note";
  if (typeof build !== "string" || !BUILD_PATTERN.test(build)) return "invalid build";
  for (const [name, value] of [["appVersion", appVersion], ["device", device], ["system", system]]) {
    if (typeof value !== "string" || value.length > 64) return `invalid ${name}`;
  }
  if (screenshot !== undefined) {
    if (typeof screenshot !== "string") return "invalid screenshot";
    const size = decodedBase64Size(screenshot);
    if (size === null || size === 0 || size > MAX_SCREENSHOT_BYTES) return "invalid screenshot";
  }
  if (logs !== undefined) {
    if (typeof logs !== "string" || new TextEncoder().encode(logs).length > MAX_LOGS_BYTES) {
      return "invalid logs";
    }
  }
  return null;
}

function retryAfterSeconds(deviceId, env, nowMs) {
  const limit = Number(env.RATE_LIMIT) || 5;
  const windowMs = (Number(env.RATE_WINDOW_SECONDS) || 3600) * 1000;
  for (const [id, entry] of windows) {
    if (nowMs - entry.start >= windowMs) windows.delete(id);
  }
  const entry = windows.get(deviceId);
  if (!entry) {
    windows.set(deviceId, { start: nowMs, count: 1 });
    return 0;
  }
  if (entry.count >= limit) {
    return Math.max(1, Math.ceil((entry.start + windowMs - nowMs) / 1000));
  }
  entry.count += 1;
  return 0;
}

class GitHubError extends Error {
  constructor(status) {
    super(`github ${status}`);
    this.status = status;
  }
}

function githubClient(env, fetchFn) {
  const base = `https://api.github.com/repos/${env.GITHUB_REPO}`;
  return async function call(method, path, body) {
    const response = await fetchFn(`${base}${path}`, {
      method,
      headers: {
        Authorization: `Bearer ${env.GITHUB_TOKEN}`,
        Accept: "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "voicemux-feedback-relay",
        ...(body === undefined ? {} : { "Content-Type": "application/json" }),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    let data = null;
    try {
      data = await response.json();
    } catch {
      data = null;
    }
    return { status: response.status, ok: response.ok, data };
  };
}

async function ensureBranch(call) {
  const existing = await call("GET", `/branches/${BRANCH}`);
  if (existing.ok) return;
  if (existing.status !== 404) throw new GitHubError(existing.status);
  const tree = await call("POST", "/git/trees", {
    tree: [{
      path: "README.md",
      mode: "100644",
      type: "blob",
      content: "Screenshots and logs attached to shake reports. Safe to prune.\n",
    }],
  });
  if (!tree.ok) throw new GitHubError(tree.status);
  const commit = await call("POST", "/git/commits", {
    message: "Start the screenshots branch",
    tree: tree.data.sha,
    parents: [],
  });
  if (!commit.ok) throw new GitHubError(commit.status);
  const ref = await call("POST", "/git/refs", {
    ref: `refs/heads/${BRANCH}`,
    sha: commit.data.sha,
  });
  // A 422 means another request created the branch first.
  if (!ref.ok && ref.status !== 422) throw new GitHubError(ref.status);
}

async function ensureLabels(call, names) {
  for (const name of names) {
    if (knownLabels.has(name)) continue;
    const found = await call("GET", `/labels/${encodeURIComponent(name)}`);
    if (found.ok) {
      knownLabels.add(name);
      continue;
    }
    if (found.status !== 404) {
      console.error("label_check_failed", found.status);
      continue;
    }
    const color = LABEL_COLORS[name.startsWith("build-") ? "build" : name];
    const created = await call("POST", "/labels", { name, color });
    // A 422 means the label already exists.
    if (created.ok || created.status === 422) knownLabels.add(name);
    else console.error("label_create_failed", created.status);
  }
}

function encodePath(path) {
  return path.split("/").map(encodeURIComponent).join("/");
}

async function putFile(call, path, base64, message) {
  const result = await call("PUT", `/contents/${encodePath(path)}`, {
    message,
    content: base64,
    branch: BRANCH,
  });
  if (!result.ok) throw new GitHubError(result.status);
}

function utf8ToBase64(text) {
  const bytes = new TextEncoder().encode(text);
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  }
  return btoa(binary);
}

function randomSuffix() {
  const bytes = crypto.getRandomValues(new Uint8Array(4));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

function escapeCell(text) {
  return text.replace(/\|/g, "\\|").replace(/[\r\n]+/g, " ");
}

function issueTitle(note, build) {
  const first = note.split(/\r?\n/).find((line) => line.trim() !== "");
  if (!first) return `Report from build ${build}`;
  return first.trim().slice(0, 80);
}

function tailFitting(text, budget) {
  if (budget <= 0) return "";
  if (text.length <= budget) return text;
  const tail = text.slice(text.length - budget);
  // Drop a partial first line so the excerpt starts cleanly.
  const newline = tail.indexOf("\n");
  return newline >= 0 ? tail.slice(newline + 1) : tail;
}

function fenceFor(text) {
  let ticks = "```";
  while (text.includes(ticks)) ticks += "`";
  return ticks;
}

function logsSection(summary, text) {
  const ticks = fenceFor(text);
  return `<details>\n<summary>${summary}</summary>\n\n${ticks}\n${text}\n${ticks}\n</details>\n`;
}

async function createReport(payload, env, fetchFn, nowMs) {
  const call = githubClient(env, fetchFn);
  const repo = env.GITHUB_REPO;
  const iso = new Date(nowMs).toISOString();
  const month = iso.slice(0, 7);
  const stamp = iso.replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z");
  const name = `${payload.build}-${stamp}-${randomSuffix()}`;

  let screenshotPath = null;
  if (payload.screenshot !== undefined || payload.logs !== undefined) {
    await ensureBranch(call);
  }
  if (payload.screenshot !== undefined) {
    screenshotPath = `screenshots/${month}/${name}.png`;
    await putFile(call, screenshotPath, payload.screenshot, `Screenshot for build ${payload.build}`);
  }

  const rows = [
    ["App version", payload.appVersion],
    ["Build", payload.build],
    ["Device", payload.device],
    ["System", payload.system],
    ["Device id", payload.deviceId],
  ];
  let head = payload.note.trim() === "" ? "_No note._\n\n" : `${fenceFor(payload.note)}\n${payload.note}\n${fenceFor(payload.note)}\n\n`;
  head += "| Field | Value |\n| --- | --- |\n";
  for (const [field, value] of rows) head += `| ${field} | ${escapeCell(value)} |\n`;
  head += "\n";
  if (screenshotPath) {
    head += `![Screenshot](https://github.com/${repo}/blob/${BRANCH}/${encodePath(screenshotPath)}?raw=true)\n\n`;
  }

  let body = head;
  if (payload.logs !== undefined && payload.logs !== "") {
    const whole = head + logsSection("Logs", payload.logs);
    if (whole.length <= MAX_BODY_CHARS) {
      body = whole;
    } else {
      const logsPath = `logs/${month}/${name}.txt`;
      await putFile(call, logsPath, utf8ToBase64(payload.logs), `Logs for build ${payload.build}`);
      const link = `[Full logs](https://github.com/${repo}/blob/${BRANCH}/${encodePath(logsPath)})\n\n`;
      const frame = logsSection("Log tail", "").length;
      // The slack covers a longer fence if the tail contains backticks.
      const budget = MAX_BODY_CHARS - head.length - link.length - frame - 200;
      body = head + link + logsSection("Log tail", tailFitting(payload.logs, budget));
    }
  }

  const labels = ["testflight", "bug", `build-${payload.build}`];
  await ensureLabels(call, labels);
  const issue = await call("POST", "/issues", {
    title: issueTitle(payload.note, payload.build),
    body,
    labels,
  });
  if (!issue.ok) throw new GitHubError(issue.status);
  return { issue: issue.data.html_url, number: issue.data.number };
}

export async function handle(request, env, { fetch: fetchFn = fetch, now = Date.now } = {}) {
  const url = new URL(request.url);
  if (url.pathname !== "/report") return json(404, { error: "not found" });
  if (request.method !== "POST") return json(405, { error: "method not allowed" }, { Allow: "POST" });

  if (!env.GITHUB_TOKEN || !env.RELAY_KEY || !env.GITHUB_REPO) {
    return json(500, { error: "not configured" });
  }
  if (!keysMatch(request.headers.get("X-Relay-Key") ?? "", env.RELAY_KEY)) {
    return json(401, { error: "unauthorized" });
  }

  let payload;
  try {
    payload = await request.json();
  } catch {
    return json(400, { error: "invalid json" });
  }
  const problem = validate(payload);
  if (problem) return json(400, { error: problem });

  const nowMs = now();
  const retryAfter = retryAfterSeconds(payload.deviceId, env, nowMs);
  if (retryAfter > 0) {
    return json(429, { error: "rate limited" }, { "Retry-After": String(retryAfter) });
  }

  try {
    const result = await createReport(payload, env, fetchFn, nowMs);
    console.log("report_created");
    return json(201, result);
  } catch (error) {
    if (error instanceof GitHubError) {
      console.error("github_failed", error.status);
      return json(502, { error: "github failed", status: error.status });
    }
    console.error("relay_failed");
    return json(502, { error: "github failed" });
  }
}

export default {
  fetch(request, env) {
    return handle(request, env, { fetch: (...args) => fetch(...args) });
  },
};
