const MAX_NOTE = 5000;
const MAX_SCREENSHOT_BYTES = 8 * 1024 * 1024;
const MAX_LOGS_BYTES = 2 * 1024 * 1024;
const MAX_BODY_CHARS = 60000;
const BUILD_PATTERN = /^[0-9A-Za-z._-]{1,32}$/;
const BASE64_PATTERN = /^[A-Za-z0-9+/]*={0,2}$/;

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

const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const MIN_SIDE = 320;
const MAX_SIDE = 3000;

// A shake report's screenshot is a PNG the size of a phone screen. Anything else is refused, so the relay
// can't be used to host arbitrary pictures.
function looksLikePhoneScreenshot(base64) {
  let head;
  try {
    head = base64ToBytes(base64.slice(0, 32));
  } catch {
    return false;
  }
  if (head.length < 24) return false;
  if (!PNG_SIGNATURE.every((byte, i) => head[i] === byte)) return false;
  if (String.fromCharCode(...head.subarray(12, 16)) !== "IHDR") return false;
  const view = new DataView(head.buffer, head.byteOffset, head.byteLength);
  const width = view.getUint32(16);
  const height = view.getUint32(20);
  const inRange = (side) => side >= MIN_SIDE && side <= MAX_SIDE;
  return inRange(width) && inRange(height);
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
    if (!looksLikePhoneScreenshot(screenshot)) return "invalid screenshot";
  }
  if (logs !== undefined) {
    if (typeof logs !== "string" || new TextEncoder().encode(logs).length > MAX_LOGS_BYTES) {
      return "invalid logs";
    }
  }
  return null;
}

function retryAfterSeconds(key, limit, env, nowMs) {
  const windowMs = (Number(env.RATE_WINDOW_SECONDS) || 3600) * 1000;
  for (const [id, entry] of windows) {
    if (nowMs - entry.start >= windowMs) windows.delete(id);
  }
  const entry = windows.get(key);
  if (!entry) {
    windows.set(key, { start: nowMs, count: 1 });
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

class StorageError extends Error {}

// The total number of reports a day across every device, so a leaked relay key can only do bounded damage.
// Each report leaves a small marker object under reports/<day>/; the count is a list of that prefix.
async function dailyReportsLeft(env, day) {
  const limit = Number(env.DAILY_LIMIT) || 30;
  let listed;
  try {
    listed = await env.REPORTS.list({ prefix: `reports/${day}/`, limit });
  } catch {
    throw new StorageError();
  }
  return limit - listed.objects.length;
}

function secondsUntilNextDay(nowMs) {
  const next = new Date(nowMs);
  next.setUTCHours(24, 0, 0, 0);
  return Math.max(1, Math.ceil((next.getTime() - nowMs) / 1000));
}

function base64ToBytes(base64) {
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

// Puts a report's file in the R2 bucket and returns the URL this Worker serves it at, so the issue can show
// the picture and link the logs. Deleting the object from the bucket removes it for good.
async function putObject(env, origin, key, body, contentType) {
  try {
    await env.REPORTS.put(key, body, { httpMetadata: { contentType } });
  } catch {
    throw new StorageError();
  }
  return `${origin}/files/${encodePath(key)}`;
}

const FILE_KEY = /^(screenshots|logs)\/\d{4}-\d{2}\/[0-9A-Za-z._-]+\.(png|txt)$/;

async function serveFile(request, env, url) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return json(405, { error: "method not allowed" }, { Allow: "GET, HEAD" });
  }
  let key;
  try {
    key = decodeURIComponent(url.pathname.slice("/files/".length));
  } catch {
    return json(404, { error: "not found" });
  }
  if (!env.REPORTS || !FILE_KEY.test(key)) return json(404, { error: "not found" });
  const object = await env.REPORTS.get(key);
  if (!object) return json(404, { error: "not found" });
  const headers = {
    "Content-Type": key.endsWith(".png") ? "image/png" : "text/plain; charset=utf-8",
    "Cache-Control": "public, max-age=86400",
    "X-Content-Type-Options": "nosniff",
  };
  return new Response(request.method === "HEAD" ? null : object.body, { status: 200, headers });
}

function randomSuffix() {
  const bytes = crypto.getRandomValues(new Uint8Array(4));
  return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
}

// Device fields go in as code spans, so a value can't mention anyone, link anywhere or add markup.
function escapeCell(text) {
  const plain = text.replace(/`/g, "'").replace(/\|/g, "/").replace(/[\r\n]+/g, " ").trim();
  return plain === "" ? "" : `\`${plain}\``;
}

function issueTitle(note, build) {
  const first = note.split(/\r?\n/).find((line) => line.trim() !== "");
  if (!first) return `Report from build ${build}`;
  // A zero-width space after @ keeps a title from mentioning anyone.
  return first.trim().slice(0, 80).replace(/@/g, "@\u200b");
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

async function createReport(payload, env, fetchFn, nowMs, origin) {
  const call = githubClient(env, fetchFn);
  const iso = new Date(nowMs).toISOString();
  const month = iso.slice(0, 7);
  const stamp = iso.replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z");
  const name = `${payload.build}-${stamp}-${randomSuffix()}`;

  let screenshotURL = null;
  if (payload.screenshot !== undefined) {
    screenshotURL = await putObject(env, origin, `screenshots/${month}/${name}.png`, base64ToBytes(payload.screenshot), "image/png");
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
  if (screenshotURL) head += `![Screenshot](${screenshotURL})\n\n`;

  let body = head;
  if (payload.logs !== undefined && payload.logs !== "") {
    const whole = head + logsSection("Logs", payload.logs);
    if (whole.length <= MAX_BODY_CHARS) {
      body = whole;
    } else {
      const logsURL = await putObject(env, origin, `logs/${month}/${name}.txt`, payload.logs, "text/plain; charset=utf-8");
      const link = `[Full logs](${logsURL})\n\n`;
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
  try {
    await env.REPORTS.put(`reports/${iso.slice(0, 10)}/${name}`, String(issue.data.number));
  } catch {
    console.error("count_mark_failed");
  }
  return { issue: issue.data.html_url, number: issue.data.number };
}

export async function handle(request, env, { fetch: fetchFn = fetch, now = Date.now } = {}) {
  const url = new URL(request.url);
  if (url.pathname.startsWith("/files/")) return serveFile(request, env, url);
  if (url.pathname !== "/report") return json(404, { error: "not found" });
  if (request.method !== "POST") return json(405, { error: "method not allowed" }, { Allow: "POST" });

  if (!env.GITHUB_TOKEN || !env.RELAY_KEY || !env.GITHUB_REPO || !env.REPORTS) {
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
  const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
  const retryAfter = Math.max(
    retryAfterSeconds(`device:${payload.deviceId}`, Number(env.RATE_LIMIT) || 5, env, nowMs),
    retryAfterSeconds(`ip:${ip}`, Number(env.IP_RATE_LIMIT) || 10, env, nowMs),
  );
  if (retryAfter > 0) {
    return json(429, { error: "rate limited" }, { "Retry-After": String(retryAfter) });
  }
  try {
    if ((await dailyReportsLeft(env, new Date(nowMs).toISOString().slice(0, 10))) <= 0) {
      console.error("daily_limit_reached");
      return json(429, { error: "daily limit reached" }, { "Retry-After": String(secondsUntilNextDay(nowMs)) });
    }
  } catch {
    console.error("storage_failed");
    return json(502, { error: "storage failed" });
  }

  try {
    const result = await createReport(payload, env, fetchFn, nowMs, url.origin);
    console.log("report_created");
    return json(201, result);
  } catch (error) {
    if (error instanceof StorageError) {
      console.error("storage_failed");
      return json(502, { error: "storage failed" });
    }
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
