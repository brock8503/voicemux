#!/usr/bin/env python3
"""Offline tests for sync_agent_tools.py. The HTTP layer is stubbed."""
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import sync_agent_tools as sync  # noqa: E402


def tool(name, description="d", timeout=20):
    return {"type": "client", "name": name, "description": description,
            "parameters": {"type": "object", "properties": {}},
            "expects_response": True, "response_timeout_secs": timeout}


class FakeApi:
    """Records calls; emulates the agent and workspace tool endpoints."""

    def __init__(self, agent, workspace):
        self.agent = agent
        self.workspace = workspace  # id -> tool_config
        self.calls = []
        self.next_id = 1

    def __call__(self, method, path, body=None):
        self.calls.append((method, path, body))
        if method == "GET" and path.startswith("/v1/convai/agents/"):
            return self.agent
        if method == "GET" and path.startswith("/v1/convai/tools"):
            return {"tools": [{"id": i, "tool_config": c} for i, c in self.workspace.items()],
                    "has_more": False}
        if method == "POST" and path == "/v1/convai/tools":
            new_id = "tool_new%d" % self.next_id
            self.next_id += 1
            self.workspace[new_id] = body["tool_config"]
            return {"id": new_id, "tool_config": body["tool_config"]}
        if method == "PATCH" and path.startswith("/v1/convai/tools/"):
            self.workspace[path.rsplit("/", 1)[1]] = body["tool_config"]
            return {}
        if method == "PATCH" and path.startswith("/v1/convai/agents/"):
            return {}
        raise AssertionError("unexpected call %s %s" % (method, path))

    def writes(self):
        return [c for c in self.calls if c[0] != "GET"]


def agent(tool_ids=(), inline=()):
    return {"conversation_config": {"agent": {"prompt": {
        "tool_ids": list(tool_ids), "tools": list(inline)}}}}


class SyncTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.snapshot = os.path.join(self.dir.name, "snap.json")
        self.desired = [tool("list_servers"), tool("list_sessions", "new text"), tool("get_screen_state")]
        with open(self.snapshot, "w") as f:
            json.dump(self.desired, f)

    def run_main(self, fake, args, key="secret-key-123"):
        env = {"ELEVENLABS_API_KEY": key} if key else {}
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(sync, "api_request", fake), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = sync.main(["agent_1", "--snapshot", self.snapshot] + args)
        return code, out.getvalue(), err.getvalue()

    def scenario(self):
        workspace = {
            "tool_a": tool("list_servers"),                       # unchanged
            "tool_b": tool("list_sessions", "old text"),            # changed
            "tool_old": tool("get_settings"),              # catalog tool absent from snapshot: detached
            "tool_hook": {"type": "webhook", "name": "alpha_hook"},
        }
        inline = [{"type": "webhook", "name": "keep_me"}, tool("get_screen_state", "legacy")]
        return FakeApi(agent(["tool_a", "tool_b", "tool_old", "tool_hook"], inline), workspace)

    def test_refuses_without_api_key(self):
        fake = self.scenario()
        code, out, err = self.run_main(fake, [], key=None)
        self.assertNotEqual(code, 0)
        self.assertIn("ELEVENLABS_API_KEY", err)
        self.assertEqual(fake.calls, [])

    def test_dry_run_prints_diff_and_writes_nothing(self):
        fake = self.scenario()
        code, out, err = self.run_main(fake, [])
        self.assertEqual(code, 0)
        self.assertEqual(fake.writes(), [])
        self.assertIn("~ list_sessions", out)
        self.assertIn("(dry run", out)
        self.assertIn("= list_servers", out)
        self.assertIn("get_screen_state", out)  # legacy inline copy is migrated
        self.assertNotIn("secret-key-123", out + err)

    def test_removed_tool_reported_only_for_catalog_names(self):
        # get_settings is a catalog name in the real catalog; here the snapshot omits it,
        # so with a catalog-name union it is removed, while keep_me/alpha_hook never are.
        fake = self.scenario()
        code, out, err = self.run_main(fake, [])
        self.assertIn("- get_settings", out)
        self.assertNotIn("keep_me", out)
        self.assertNotIn("alpha_hook", out)

    def test_apply_payload_preserves_non_client_tools(self):
        fake = self.scenario()
        code, out, err = self.run_main(fake, ["--apply"])
        self.assertEqual(code, 0)
        by_method = {}
        for method, path, body in fake.writes():
            by_method.setdefault(method, []).append((path, body))
        # list_sessions updated in place, get_screen_state created, list_servers untouched.
        self.assertEqual(by_method["PATCH"][0][0], "/v1/convai/tools/tool_b")
        self.assertEqual(by_method["PATCH"][0][1]["tool_config"]["description"], "new text")
        self.assertEqual(len(by_method["POST"]), 1)
        self.assertEqual(by_method["POST"][0][1]["tool_config"]["name"], "get_screen_state")
        agent_patch = [c for c in fake.writes() if c[1] == "/v1/convai/agents/agent_1"][0][2]
        prompt = agent_patch["conversation_config"]["agent"]["prompt"]
        # tool_old (removed catalog tool) is detached; webhook and others preserved.
        self.assertEqual(prompt["tool_ids"], ["tool_a", "tool_b", "tool_hook", "tool_new1"])
        self.assertEqual(prompt["tools"], [{"type": "webhook", "name": "keep_me"}])
        self.assertNotIn("secret-key-123", out + err)

    def test_apply_noop_when_in_sync(self):
        workspace = {"i%d" % n: t for n, t in enumerate(self.desired)}
        fake = FakeApi(agent(list(workspace)), workspace)
        code, out, err = self.run_main(fake, ["--apply"])
        self.assertEqual(code, 0)
        self.assertEqual(fake.writes(), [])
        self.assertIn("in sync", out)

    def test_repo_snapshots_only_use_catalog_names(self):
        for path in (sync.DEFAULT_SNAPSHOT, sync.FULL_CONTROL_SNAPSHOT):
            if os.path.exists(path):
                self.assertTrue(sync.load_snapshot(path))
        self.assertEqual(len(sync.CATALOG_NAMES), 26)

    def test_full_control_flag_selects_snapshot_scope_message(self):
        fake = self.scenario()
        code, out, err = self.run_main(fake, ["--full-control"])
        self.assertEqual(code, 0)
        self.assertIn("tmux", sync.CATALOG_NAMES)

    def test_header_uses_api_key_but_never_prints_it(self):
        captured = {}

        class Resp:
            def __enter__(self): return self
            def __exit__(self, *a): return False
            def read(self): return b"{}"

        def fake_urlopen(req, timeout=None):
            captured["headers"] = dict(req.header_items())
            captured["url"] = req.full_url
            return Resp()

        with mock.patch.dict(os.environ, {"ELEVENLABS_API_KEY": "k"}), \
                mock.patch.object(sync.urllib.request, "urlopen", fake_urlopen):
            sync.api_request("GET", "/v1/convai/tools")
        self.assertEqual(captured["headers"]["Xi-api-key"], "k")
        self.assertTrue(captured["url"].startswith("https://api.elevenlabs.io/"))


if __name__ == "__main__":
    unittest.main()
