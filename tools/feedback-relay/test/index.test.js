import { test } from "node:test";
import assert from "node:assert/strict";
import { handle, resetLabelCache } from "../src/index.js";

const env = {
  GITHUB_TOKEN: "ghp_test",
  RELAY_KEY: "secret-key",
  GITHUB_REPO: "owner/repo",
  RATE_LIMIT: "5",
  RATE_WINDOW_SECONDS: "3600",
};
const NOW = Date.UTC(2026, 11, 6, 10, 30, 0);
const PNG = btoa("fake png bytes");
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

function mockGitHub({ branchExists = true } = {}) {
  const calls = [];
  const fetch = async (url, init) => {
    const body = init.body ? JSON.parse(init.body) : undefined;
    calls.push({ url, method: init.method, headers: init.headers, body });
    const path = new URL(url).pathname.replace("/repos/owner/repo", "");
    const reply = (status, data) => new Response(JSON.stringify(data), { status });
    if (path === "/branches/screenshots") return reply(branchExists ? 200 : 404, {});
    if (path === "/git/trees") return reply(201, { sha: "tree1" });
    if (path === "/git/commits") return reply(201, { sha: "commit1" });
    if (path === "/git/refs") return reply(201, {});
    if (path.startsWith("/contents/")) return reply(201, {});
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

test("happy path creates the branch, uploads the PNG and opens the issue", async () => {
  const gh = mockGitHub({ branchExists: false });
  const res = await handle(req(payload()), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(res.status, 201);
  assert.deepEqual(await res.json(), { issue: "https://github.com/owner/repo/issues/7", number: 7 });

  const commit = gh.calls.find((c) => c.url.endsWith("/git/commits"));
  assert.deepEqual(commit.body.parents, []);
  const ref = gh.calls.find((c) => c.url.endsWith("/git/refs"));
  assert.equal(ref.body.ref, "refs/heads/screenshots");

  const put = gh.calls.find((c) => c.method === "PUT");
  assert.equal(put.body.branch, "screenshots");
  assert.equal(put.body.content, PNG);
  assert.match(new URL(put.url).pathname, /\/contents\/screenshots\/2026-12\/487600-20261206T103000Z-[0-9a-f]{8}\.png$/);

  const issue = gh.calls.find((c) => c.url.endsWith("/issues"));
  assert.deepEqual(issue.body.labels, ["testflight", "bug", "build-487600"]);
  assert.equal(issue.body.title, "The terminal froze");
  assert.match(issue.body.body, /!\[Screenshot\]\(https:\/\/github\.com\/owner\/repo\/blob\/screenshots\/screenshots\/2026-12\/.+\.png\?raw=true\)/);
  assert.doesNotMatch(issue.body.body, /<details>/);
  assert.equal(issue.headers.Authorization, "Bearer ghp_test");
  assert.equal(issue.headers["User-Agent"], "voicemux-feedback-relay");
});

test("an existing branch is not recreated, and a 422 on the ref is tolerated", async () => {
  const gh = mockGitHub();
  await handle(req(payload()), env, { fetch: gh.fetch, now: () => NOW });
  assert.equal(gh.calls.some((c) => c.url.endsWith("/git/trees")), false);

  const fetch = async (url) => {
    const path = new URL(url).pathname.replace("/repos/owner/repo", "");
    const status = path === "/branches/screenshots" ? 404 : path === "/git/refs" ? 422 : 201;
    return new Response(JSON.stringify({ sha: "s", html_url: "u", number: 1 }), { status });
  };
  const res = await handle(req(payload()), env, { fetch, now: () => NOW });
  assert.equal(res.status, 201);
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
  const puts = gh.calls.filter((c) => c.method === "PUT");
  assert.equal(puts.length, 2);
  const logPut = puts.find((c) => new URL(c.url).pathname.includes("/contents/logs/2026-12/"));
  assert.ok(logPut.url.endsWith(".txt"));
  assert.equal(logPut.body.branch, "screenshots");
  const issue = gh.calls.find((c) => c.url.endsWith("/issues"));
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
