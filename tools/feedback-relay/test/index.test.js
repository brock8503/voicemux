import { test } from "node:test";
import assert from "node:assert/strict";
import { handle, resetLabelCache } from "../src/index.js";

function fakeBucket({ failPut = false } = {}) {
  const objects = new Map();
  return {
    objects,
    async put(key, body, options) {
      if (failPut) throw new Error("r2 down");
      const bytes = typeof body === "string" ? new TextEncoder().encode(body) : body;
      objects.set(key, { bytes, contentType: options?.httpMetadata?.contentType });
    },
    async list({ prefix, limit }) {
      const keys = [...objects.keys()].filter((k) => k.startsWith(prefix)).slice(0, limit);
      return { objects: keys.map((key) => ({ key })) };
    },
    async get(key) {
      const o = objects.get(key);
      return o ? { body: o.bytes } : null;
    },
  };
}

const bucket = fakeBucket();
const env = {
  GITHUB_TOKEN: "ghp_test",
  RELAY_KEY: "secret-key",
  GITHUB_REPO: "owner/repo",
  RATE_LIMIT: "5",
  RATE_WINDOW_SECONDS: "3600",
  IP_RATE_LIMIT: "100000",
  DAILY_LIMIT: "100000",
  REPORTS: bucket,
};
const NOW = Date.UTC(2026, 11, 6, 10, 30, 0);
// A minimal PNG header: signature, then an IHDR chunk with the given size.
function pngBase64(width = 1206, height = 2622, tail = "rest of the png") {
  const bytes = new Uint8Array(33);
  bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  const view = new DataView(bytes.buffer);
  view.setUint32(16, width);
  view.setUint32(20, height);
  const rest = new TextEncoder().encode(tail);
  const all = new Uint8Array(bytes.length + rest.length);
  all.set(bytes);
  all.set(rest, bytes.length);
  return btoa(String.fromCharCode(...all));
}
const PNG = pngBase64();
const PNG_BYTES = Uint8Array.from(atob(PNG), (c) => c.charCodeAt(0));
let counter = 0;

function payload(overrides = {}) {
  counter += 1;
  return {
    deviceId: `device-${counter}`,
    note: "The terminal froze\nafter I rotated",
    appVersion: "1.0",
    build: "487600",
    device: "iPhone17,1",
    system: "iOS 26.1",
    screenshot: PNG,
    ...overrides,
  };
}

function req(body, { key = "secret-key", method = "POST", path = "/report" } = {}) {
  return new Request(`https://relay.example${path}`, {
    method,
    headers: { "Content-Type": "application/json", "X-Relay-Key": key },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}

function mockGitHub() {
  const calls = [];
  const fetch = async (url, init) => {
    const body = init.body ? JSON.parse(init.body) : undefined;
    calls.push({ url, method: init.method, headers: init.headers, body });
    const path = new URL(url).pathname.replace("/repos/owner/repo", "");
    const reply = (status, data) => new Response(JSON.stringify(data), { status });
    if (path.startsWith("/labels/")) return reply(200, {});
    if (path === "/issues") return reply(201, { html_url: "https://github.com/owner/repo/issues/7", number: 7 });
    return reply(500, {});
  };
  return { fetch, calls };
}

test("rejects a bad key with 401", async () => {
  const gh = mockGitHub();
  const res = await handle(req(payload(), { key: "nope" }), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 401);
  assert.equal(gh.calls.length, 0);
});

test("returns 500 when secrets are missing", async () => {
  const gh = mockGitHub();
  const res = await handle(req(payload()), { ...env, GITHUB_TOKEN: undefined }, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 500);
  assert.deepEqual(await res.json(), { error: "not configured" });
});

test("returns 404 and 405 for other routes", async () => {
  const gh = mockGitHub();
  assert.equal((await handle(req({}, { path: "/x" }), env, { fetch: gh.fetch })).status, 404);
  assert.equal((await handle(req({}, { method: "GET" }), env, { fetch: gh.fetch })).status, 405);
});

test("rejects a bad build with 400", async () => {
  const gh = mockGitHub();
  const res = await handle(req(payload({ build: "bad build!" })), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 400);
  assert.equal(gh.calls.length, 0);
});

test("rejects an invalid screenshot and oversized logs with 400", async () => {
  const gh = mockGitHub();
  const a = await handle(req(payload({ screenshot: "not base64!" })), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(a.status, 400);
  const b = await handle(req(payload({ logs: "x".repeat(2 * 1024 * 1024 + 1) })), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(b.status, 400);
});

test("rate limits the sixth report from one device but not another", async () => {
  const gh = mockGitHub();
  const opts = { fetch: gh.fetch, now: () => NOW };
  for (let i = 0; i < 5; i++) {
    assert.equal((await handle(req(payload({ deviceId: "same" })), env, opts)).status, 201);
  }
  const sixth = await handle(req(payload({ deviceId: "same" })), env, opts);
  assert.equal(sixth.status, 429);
  assert.ok(Number(sixth.headers.get("Retry-After")) > 0);
  assert.equal((await handle(req(payload({ deviceId: "other" })), env, opts)).status, 201);
});

test("happy path stores the PNG in R2 and opens a public issue showing it", async () => {
  const gh = mockGitHub();
  const bucket = fakeBucket();
  const res = await handle(req(payload()), { ...env, REPORTS: bucket }, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 201);
  assert.deepEqual(await res.json(), { issue: "https://github.com/owner/repo/issues/7", number: 7 });

  // No git writes: the picture lives only in the bucket.
  assert.equal(gh.calls.some((c) => c.method === "PUT" || c.url.includes("/git/")), false);
  const key = [...bucket.objects.keys()].find((k) => /^screenshots\/2026-12\/487600-20261206T103000Z-[0-9a-f]{8}\.png$/.test(k));
  assert.ok(key);
  assert.deepEqual(bucket.objects.get(key).bytes, PNG_BYTES);
  assert.equal(bucket.objects.get(key).contentType, "image/png");

  const issue = gh.calls.find((c) => c.url.endsWith("/issues"));
  assert.deepEqual(issue.body.labels, ["testflight", "bug", "build-487600"]);
  assert.equal(issue.body.title, "The terminal froze");
  assert.ok(issue.body.body.includes(`![Screenshot](https://relay.example/files/${key})`));
  assert.doesNotMatch(issue.body.body, /<details>/);
  assert.equal(issue.headers.Authorization, "Bearer ghp_test");
  assert.equal(issue.headers["User-Agent"], "voicemux-feedback-relay");
});

test("the Worker serves a stored file without the relay key", async () => {
  const gh = mockGitHub();
  await handle(req(payload()), env, { fetch: gh.fetch, now: () => NOW });
  const issue = gh.calls.find((c) => c.url.endsWith("/issues"));
  const url = issue.body.body.match(/!\[Screenshot\]\(([^)]+)\)/)[1];
  const res = await handle(new Request(url), env, { fetch: gh.fetch });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("Content-Type"), "image/png");
  assert.equal(res.headers.get("X-Content-Type-Options"), "nosniff");
  assert.deepEqual(new Uint8Array(await res.arrayBuffer()), PNG_BYTES);
});

test("unknown, malformed and traversing file paths are 404, and writes are 405", async () => {
  const get = (path, method = "GET") => handle(new Request(`https://relay.example${path}`, { method }), env, {});
  assert.equal((await get("/files/screenshots/2026-12/missing.png")).status, 404);
  assert.equal((await get("/files/other/2026-12/x.png")).status, 404);
  assert.equal((await get("/files/screenshots/2026-12/..%2F..%2Fsecret.png")).status, 404);
  assert.equal((await get("/files/screenshots/2026-12/x.html")).status, 404);
  assert.equal((await get("/files/%E0%A4%A")).status, 404);
  assert.equal((await get("/files/screenshots/2026-12/x.png", "DELETE")).status, 405);
});

test("a storage failure returns 502 and opens no issue", async () => {
  const gh = mockGitHub();
  const res = await handle(req(payload()), { ...env, REPORTS: fakeBucket({ failPut: true }) }, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 502);
  assert.deepEqual(await res.json(), { error: "storage failed" });
  assert.equal(gh.calls.some((c) => c.url.endsWith("/issues")), false);
});

test("returns 500 when the bucket is not bound", async () => {
  const gh = mockGitHub();
  const res = await handle(req(payload()), { ...env, REPORTS: undefined }, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 500);
});

test("small logs go inline in a details block", async () => {
  const gh = mockGitHub();
  await handle(req(payload({ logs: "line one\nline two" })), env, { fetch: gh.fetch, now: () => NOW });
  const issue = gh.calls.find((c) => c.url.endsWith("/issues"));
  assert.match(issue.body.body, /<details>[\s\S]*line two[\s\S]*<\/details>/);
});

test("oversized logs go to a file and the body stays under 60,000 characters", async () => {
  const gh = mockGitHub();
  const logs = Array.from({ length: 40000 }, (_, i) => `line ${i} of the log`).join("\n");
  const res = await handle(req(payload({ logs })), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 201);
  const logKey = [...bucket.objects.keys()].find((k) => k.startsWith("logs/2026-12/") && k.endsWith(".txt"));
  assert.ok(logKey);
  assert.equal(new TextDecoder().decode(bucket.objects.get(logKey).bytes), logs);
  const issue = gh.calls.find((c) => c.url.endsWith("/issues"));
  assert.ok(issue.body.body.includes(`[Full logs](https://relay.example/files/${logKey})`));
  assert.ok(issue.body.body.length < 60000);
  assert.match(issue.body.body, /Full logs/);
  assert.match(issue.body.body, /line 39999 of the log/);
});

test("a GitHub failure returns 502 with the status only", async () => {
  const fetch = async () => new Response("{}", { status: 403 });
  const res = await handle(req(payload()), env, { fetch, now: () => NOW });
  assert.equal(res.status, 502);
  assert.deepEqual(await res.json(), { error: "github failed", status: 403 });
});

test("a note with an unclosed fence is fenced so the rest of the body survives", async () => {
  const gh = mockGitHub();
  const note = "Broke\n```swift\n<details>";
  await handle(req(payload({ note })), env, { fetch: gh.fetch, now: () => NOW });
  const body = gh.calls.find((c) => c.url.endsWith("/issues")).body.body;
  assert.ok(body.startsWith("````\n" + note + "\n````\n\n| Field"));
});

test("an empty screenshot is rejected with 400", async () => {
  const gh = mockGitHub();
  const res = await handle(req(payload({ screenshot: "" })), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 400);
  assert.equal(gh.calls.length, 0);
});

function labelMock({ getStatus = 404, postStatus = 201 } = {}) {
  const calls = [];
  const fetch = async (url, init) => {
    const path = new URL(url).pathname.replace("/repos/owner/repo", "");
    calls.push({ path, method: init.method, body: init.body ? JSON.parse(init.body) : undefined });
    const reply = (status, data) => new Response(JSON.stringify(data), { status });
    if (path.startsWith("/labels/")) return reply(getStatus, {});
    if (path === "/labels") return reply(postStatus, {});
    if (path === "/issues") return reply(201, { html_url: "u", number: 1 });
    return reply(201, { sha: "s" });
  };
  return { fetch, calls };
}

test("missing labels are created once and later reports make no label calls", async () => {
  resetLabelCache();
  const gh = labelMock();
  const opts = { fetch: gh.fetch, now: () => NOW };
  assert.equal((await handle(req(payload({ screenshot: undefined })), env, opts)).status, 201);
  const created = gh.calls.filter((c) => c.path === "/labels").map((c) => c.body.name);
  assert.deepEqual(created, ["testflight", "bug", "build-487600"]);
  assert.ok(gh.calls.filter((c) => c.path === "/labels").every((c) => /^[0-9a-f]{6}$/.test(c.body.color)));
  const before = gh.calls.length;
  assert.equal((await handle(req(payload({ screenshot: undefined })), env, opts)).status, 201);
  const later = gh.calls.slice(before);
  assert.equal(later.some((c) => c.path.startsWith("/labels")), false);
});

test("a 422 when creating a label is tolerated and cached", async () => {
  resetLabelCache();
  const gh = labelMock({ postStatus: 422 });
  const opts = { fetch: gh.fetch, now: () => NOW };
  assert.equal((await handle(req(payload({ screenshot: undefined })), env, opts)).status, 201);
  const before = gh.calls.length;
  await handle(req(payload({ screenshot: undefined })), env, opts);
  assert.equal(gh.calls.slice(before).some((c) => c.path.startsWith("/labels")), false);
});

test("a label failure still opens the issue", async () => {
  resetLabelCache();
  const gh = labelMock({ postStatus: 403 });
  const res = await handle(req(payload({ screenshot: undefined })), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 201);
  assert.ok(gh.calls.some((c) => c.path === "/issues"));
});

test("a screenshot that isn't a phone-sized PNG is refused", async () => {
  const gh = mockGitHub();
  const opts = { fetch: gh.fetch, now: () => NOW };
  const jpeg = btoa(String.fromCharCode(0xff, 0xd8, 0xff, 0xe0) + "x".repeat(40));
  for (const screenshot of [jpeg, pngBase64(64, 64), pngBase64(1206, 9000), btoa("short")]) {
    const res = await handle(req(payload({ screenshot })), env, opts);
    assert.equal(res.status, 400);
  }
  assert.equal((await handle(req(payload({ screenshot: pngBase64(2868, 1320) })), env, opts)).status, 201);
});

test("one address is limited across device ids", async () => {
  const gh = mockGitHub();
  const opts = { fetch: gh.fetch, now: () => NOW };
  const ipEnv = { ...env, IP_RATE_LIMIT: "3" };
  const fromIp = (ip) => {
    const r = req(payload());
    const headers = new Headers(r.headers);
    headers.set("CF-Connecting-IP", ip);
    return new Request(r, { headers });
  };
  for (let i = 0; i < 3; i++) assert.equal((await handle(fromIp("203.0.113.9"), ipEnv, opts)).status, 201);
  assert.equal((await handle(fromIp("203.0.113.9"), ipEnv, opts)).status, 429);
  assert.equal((await handle(fromIp("198.51.100.4"), ipEnv, opts)).status, 201);
});

test("the daily cap stops reports from every device until the next day", async () => {
  const gh = mockGitHub();
  const capEnv = { ...env, REPORTS: fakeBucket(), DAILY_LIMIT: "2" };
  const opts = { fetch: gh.fetch, now: () => NOW };
  assert.equal((await handle(req(payload()), capEnv, opts)).status, 201);
  assert.equal((await handle(req(payload()), capEnv, opts)).status, 201);
  const third = await handle(req(payload()), capEnv, opts);
  assert.equal(third.status, 429);
  assert.deepEqual(await third.json(), { error: "daily limit reached" });
  assert.equal(Number(third.headers.get("Retry-After")), 13.5 * 3600);
  const tomorrow = { fetch: gh.fetch, now: () => NOW + 14 * 3600 * 1000 };
  assert.equal((await handle(req(payload()), capEnv, tomorrow)).status, 201);
});

test("device fields and the title can't mention anyone or link anywhere", async () => {
  const gh = mockGitHub();
  const note = "@octocat it broke\nmore";
  await handle(req(payload({ note, device: "@octocat [x](https://evil.example)", system: "a|b`c" })), env, { fetch: gh.fetch, now: () => NOW });
  const issue = gh.calls.find((c) => c.url.endsWith("/issues")).body;
  assert.equal(issue.title, "@\u200boctocat it broke");
  assert.ok(issue.body.includes("| Device | `@octocat [x](https://evil.example)` |"));
  assert.ok(issue.body.includes("| System | `a/b'c` |"));
});
