#!/usr/bin/env python3
"""Offline tests for sync_agent_tools.py. The HTTP layer is stubbed."""
import contextlib
import io
import json
import os
import sys
import tempfile
import socketserver
import threading
import http.server
import urllib.error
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

    def run_main(self, fake, args, key="secret-key-123", snapshot=True):
        env = {"ELEVENLABS_API_KEY": key} if key else {}
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(sync, "api_request", fake), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = sync.main(["agent_1"] + (["--snapshot", self.snapshot] if snapshot else []) + args)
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
        # get_settings is a catalog name that the test snapshot omits, so it is detached.
        # The webhook tool and the non-catalog inline webhook are never reported or touched.
        fake = self.scenario()
        code, out, err = self.run_main(fake, [])
        self.assertIn("- get_settings", out)
        self.assertNotIn("keep_me", out)
        self.assertNotIn("alpha_hook", out)

    def agent_patches(self, fake):
        return [c[2]["conversation_config"]["agent"]["prompt"]
                for c in fake.writes() if c[1] == "/v1/convai/agents/agent_1"]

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
        ids_patch, inline_patch = self.agent_patches(fake)
        # tools and tool_ids are never sent together; the ids go first, then the inline copies are dropped.
        self.assertEqual(set(inline_patch), {"tools"})
        self.assertEqual(set(ids_patch), {"tool_ids"})
        self.assertEqual(inline_patch["tools"], [{"type": "webhook", "name": "keep_me"}])
        # tool_old (removed catalog tool) is detached; the webhook tool is preserved.
        self.assertEqual(ids_patch["tool_ids"], ["tool_a", "tool_b", "tool_hook", "tool_new1"])
        self.assertNotIn("secret-key-123", out + err)

    def test_apply_noop_when_in_sync(self):
        workspace = {"i%d" % n: t for n, t in enumerate(self.desired)}
        fake = FakeApi(agent(list(workspace)), workspace)
        code, out, err = self.run_main(fake, ["--apply"])
        self.assertEqual(code, 0)
        self.assertEqual(fake.writes(), [])
        self.assertIn("in sync", out)

    def shared_scenario(self):
        workspace = {"shared1": tool("list_servers", "someone else's")}
        return FakeApi(agent([], [{"type": "webhook", "name": "keep_me"}, tool("list_servers", "legacy")]),
                       workspace)

    def test_unattached_workspace_tool_is_skipped_without_adopt(self):
        for extra in ([], ["--apply"]):
            fake = self.shared_scenario()
            code, out, err = self.run_main(fake, extra)
            self.assertIn("workspace tool list_servers (shared1) exists but isn't attached; "
                          "rerun with --adopt-existing to overwrite it", out)
            self.assertNotIn("shared1", [c[1].rsplit("/", 1)[-1] for c in fake.writes()])
            self.assertEqual(fake.workspace["shared1"]["description"], "someone else's")
            # Its legacy inline copy is kept because nothing replaced it.
            for prompt in self.agent_patches(fake):
                self.assertNotIn("tools", prompt)
            self.assertNotIn("in sync.", out.replace("Not in sync", ""))
            self.assertIn("Not in sync: skipped list_servers", out)

    def test_skipped_tool_is_never_reported_as_in_sync(self):
        # Everything else matches, so there is nothing to write; the skip must still be reported.
        workspace = {"i1": tool("list_sessions", "new text"), "i2": tool("get_screen_state"),
                     "shared1": tool("list_servers", "someone else's")}
        fake = FakeApi(agent(["i1", "i2"]), workspace)
        for extra in ([], ["--apply"]):
            code, out, err = self.run_main(fake, extra)
            self.assertEqual(code, 0)
            self.assertNotIn("Agent is in sync.", out)
            self.assertIn("Not in sync: skipped list_servers", out)
        self.assertEqual(fake.writes(), [])

    def test_identical_unattached_tool_is_attached_without_adopt(self):
        workspace = {"same1": tool("list_servers"), "i1": tool("list_sessions", "new text"),
                     "i2": tool("get_screen_state")}
        fake = FakeApi(agent(["i1", "i2"]), workspace)
        code, out, err = self.run_main(fake, ["--apply"])
        self.assertEqual(code, 0)
        self.assertIn("+ list_servers (attach existing workspace tool)", out)
        self.assertEqual([c[0] for c in fake.writes()], ["PATCH"])
        self.assertEqual(self.agent_patches(fake), [{"tool_ids": ["i1", "i2", "same1"]}])
        self.assertNotIn("skipped", out)

    def test_adopt_existing_overwrites_and_attaches(self):
        fake = self.shared_scenario()
        code, out, err = self.run_main(fake, ["--apply", "--adopt-existing"])
        self.assertEqual(code, 0)
        self.assertEqual(fake.workspace["shared1"]["description"], "d")
        ids_patch, inline_patch = self.agent_patches(fake)
        self.assertIn("shared1", ids_patch["tool_ids"])
        self.assertEqual(inline_patch, {"tools": [{"type": "webhook", "name": "keep_me"}]})

    def test_duplicate_workspace_names_abort(self):
        fake = self.shared_scenario()
        fake.workspace["shared2"] = tool("list_servers")
        with self.assertRaises(SystemExit) as caught:
            self.run_main(fake, ["--apply", "--adopt-existing"])
        self.assertIn("shared1", str(caught.exception))
        self.assertIn("shared2", str(caught.exception))
        self.assertEqual(fake.writes(), [])

    def test_partial_failure_rerun_creates_no_duplicate(self):
        fake = FakeApi(agent([]), {})
        real = fake.__call__

        def failing(method, path, body=None):
            if method == "PATCH" and path.startswith("/v1/convai/agents/"):
                fake.calls.append((method, path, body))
                raise RuntimeError("boom")
            return real(method, path, body)

        err = self.run_failing(failing, RuntimeError)
        posts = lambda: [c for c in fake.calls if c[0] == "POST"]
        self.assertEqual(len(posts()), 3)
        self.assertIn("were created but may not be attached: get_screen_state (tool_new3), "
                      "list_servers (tool_new1), list_sessions (tool_new2)", err)
        fake.calls.clear()
        code, out, err = self.run_main(fake, ["--apply", "--adopt-existing"])
        self.assertEqual(code, 0)
        self.assertEqual(posts(), [])
        self.assertEqual(len(self.agent_patches(fake)[0]["tool_ids"]), 3)

    def run_failing(self, fake, error):
        """Runs --apply expecting `error`; returns what was printed to stderr."""
        err = io.StringIO()
        with mock.patch.dict(os.environ, {"ELEVENLABS_API_KEY": "k"}, clear=True), \
                mock.patch.object(sync, "api_request", fake), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            with self.assertRaises(error):
                sync.main(["agent_1", "--snapshot", self.snapshot, "--apply"])
        return err.getvalue()

    def test_no_partial_failure_hint_when_nothing_was_created(self):
        fake = FakeApi(agent([]), {})

        def failing(method, path, body=None):
            if method == "POST":
                raise RuntimeError("boom")
            return fake(method, path, body)

        err = self.run_failing(failing, RuntimeError)
        self.assertNotIn("adopt-existing", err)
        self.assertEqual(fake.writes(), [])

    def test_catalog_names_fixture_matches_expected_by_value(self):
        expected = sorted("""
            list_servers list_sessions get_screen_state read_pane get_settings
            open_session switch_session focus_window focus_pane zoom_pane go_home
            type_text send_keys run_command new_window split_pane rename_window run_shortcut
            update_settings close_pane close_window kill_session disconnect tmux
            recall_history set_agent_view end_conversation scroll_terminal list_links open_link
            schedule_check_in cancel_check_in""".split())
        with open(sync.NAMES_FIXTURE) as handle:
            self.assertEqual(json.load(handle), expected)
        self.assertEqual(sorted(sync.CATALOG_NAMES), expected)

    def test_repo_snapshots_exist_and_use_catalog_names(self):
        for path, count in ((sync.DEFAULT_SNAPSHOT, 31), (sync.FULL_CONTROL_SNAPSHOT, 32)):
            self.assertTrue(os.path.exists(path), path)
            self.assertEqual(len(sync.load_snapshot(path)), count)

    def test_full_control_flag_selects_full_snapshot_path(self):
        full = os.path.join(self.dir.name, "full.json")
        with open(full, "w") as f:
            json.dump(self.desired + [tool("tmux")], f)
        for flag, path, expected in (([], self.snapshot, "snap.json"), (["--full-control"], full, "full.json")):
            fake = self.scenario()
            with mock.patch.object(sync, "DEFAULT_SNAPSHOT", self.snapshot), \
                    mock.patch.object(sync, "FULL_CONTROL_SNAPSHOT", full):
                code, out, err = self.run_main(fake, flag, snapshot=False)
            self.assertIn(expected, out)
        self.assertIn("+ tmux", out)

    def test_invalid_agent_id_rejected(self):
        fake = self.scenario()
        with self.assertRaises(SystemExit):
            with mock.patch.dict(os.environ, {"ELEVENLABS_API_KEY": "k"}), \
                    contextlib.redirect_stderr(io.StringIO()):
                sync.main(["../x?y=1", "--snapshot", self.snapshot])
        self.assertEqual(fake.calls, [])

    def test_pagination_stops_on_repeated_cursor(self):
        calls = []

        def fake(method, path, body=None):
            calls.append(path)
            return {"tools": [], "has_more": True, "next_cursor": "same"}

        with mock.patch.object(sync, "api_request", fake):
            sync.list_workspace_client_tools()
        self.assertEqual(len(calls), 2)


class Handler(http.server.BaseHTTPRequestHandler):
    seen = []

    def log_message(self, *args):
        pass

    def do_GET(self):
        Handler.seen.append((self.server.server_port, self.path, self.headers.get("xi-api-key")))
        if self.path.startswith("/redirect"):
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:%d/target" % self.server.other_port)
            self.end_headers()
        elif self.path.startswith("/unauthorized"):
            body = ("bad key " + (self.headers.get("xi-api-key") or "")).encode()
            self.send_response(401)
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"{}")


class LocalServer(http.server.HTTPServer):
    def server_bind(self):  # skip the slow reverse DNS lookup HTTPServer does
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "127.0.0.1", self.socket.getsockname()[1]


class NetworkTests(unittest.TestCase):
    def setUp(self):
        Handler.seen = []
        self.servers = [LocalServer(("127.0.0.1", 0), Handler) for _ in range(2)]
        self.servers[0].other_port = self.servers[1].server_port
        for server in self.servers:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            self.addCleanup(server.server_close)
            self.addCleanup(server.shutdown)
        env = mock.patch.dict(os.environ, {"ELEVENLABS_API_KEY": "topsecretkey"})
        env.start()
        self.addCleanup(env.stop)
        base = mock.patch.object(sync, "API_BASE", "http://127.0.0.1:%d" % self.servers[0].server_port)
        base.start()
        self.addCleanup(base.stop)

    def test_redirects_are_not_followed(self):
        with self.assertRaises(SystemExit) as caught:
            sync.api_request("GET", "/redirect")
        self.assertIn("302", str(caught.exception))
        self.assertEqual([port for port, _, _ in Handler.seen], [self.servers[0].server_port])

    def test_http_error_body_redacts_key(self):
        with self.assertRaises(SystemExit) as caught:
            sync.api_request("GET", "/unauthorized")
        self.assertIn("401", str(caught.exception))
        self.assertIn("***", str(caught.exception))
        self.assertNotIn("topsecretkey", str(caught.exception))

    def test_url_error_reason_redacts_key(self):
        class Opener:
            def open(self, *args, **kwargs):
                raise urllib.error.URLError("cannot reach host with key topsecretkey")

        with mock.patch.object(sync, "build_opener", lambda: Opener()):
            with self.assertRaises(SystemExit) as caught:
                sync.api_request("GET", "/x")
        self.assertNotIn("topsecretkey", str(caught.exception))
        self.assertIn("***", str(caught.exception))

    def test_header_sent_to_configured_host(self):
        sync.api_request("GET", "/ok")
        self.assertEqual(Handler.seen[0][2], "topsecretkey")


if __name__ == "__main__":
    from test_sync_agent_tools_retired import RetiredToolTests  # noqa: E402,F401
    unittest.main()
